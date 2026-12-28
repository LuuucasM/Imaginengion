//! Data files (ScriptExport.DataExports, DataComponent plan step 2): which struct a file holds (the one named after it,
//! or the whole file), what its DLL hands the engine (its fields and nothing that runs), its instances, and a new build
//! keeping values by field name as a script's does. Exported in-process as ScriptValuesTests does; the real build (zig
//! build script -Dscript_kind=data) and its compile errors are only checked by hand. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const AssetVar = @import("../../Scripts/AssetVar.zig");
const Tmpl = @import("../../Scripts/Tmpl.zig").Tmpl;
const Entity = @import("../../ECSObjects/Entity.zig");

/// A data file written as a struct named after the file, ItemLooks.zig, with a helper function
const ItemLooksFile = struct {
    pub const ItemLooks = struct {
        Icon: AssetVar.Texture = .none,
        InHand: Tmpl(Entity) = .uninit,
        Damage: f32 = 5,

        pub fn DamageAfterArmor(self: ItemLooks, armor: f32) f32 {
            return @max(self.Damage - armor, 0);
        }
    };
};

/// The same written as the whole file
const WholeFile = struct {
    Damage: f32 = 5,
    Weight: u32 = 2,
};

/// A file with a declaration by the file's name that isn't a struct: the whole file is the data
const NotAStruct = struct {
    pub const Stats = 3;
    Health: i32 = 10,
};

/// ItemLooks after an edit: Damage kept, Icon now a number, Weight new
const ItemLooksEdited = struct {
    pub const ItemLooks = struct {
        Icon: f32 = 0.5,
        Damage: f32 = 5,
        Weight: u32 = 2,
    };
};

test "a data file is the struct named after it, or the whole file when it has none" {
    try std.testing.expect(ScriptExport.DataOf(ItemLooksFile, "ItemLooks") == ItemLooksFile.ItemLooks);
    try std.testing.expect(ScriptExport.DataOf(WholeFile, "WholeFile") == WholeFile);
    try std.testing.expect(ScriptExport.DataOf(NotAStruct, "Stats") == NotAStruct);
    //another file's name finds nothing in it
    try std.testing.expect(ScriptExport.DataOf(ItemLooksFile, "Other") == ItemLooksFile);
}

test "a data file's DLL hands over its fields and nothing that runs" {
    const info = ScriptExport.DataExports(ItemLooksFile, "ItemLooks", &.{}).info;
    const fields = info.Fields();
    try std.testing.expectEqual(@as(usize, 3), fields.len);
    try std.testing.expectEqualStrings("Icon", fields[0].Name());
    try std.testing.expectEqual(ScriptABI.FieldKind.Texture, fields[0].mKind);
    try std.testing.expectEqual(ScriptABI.FieldKind.EntityTmpl, fields[1].mKind);
    try std.testing.expectEqual(ScriptABI.FieldKind.F32, fields[2].mKind);
    try std.testing.expectEqual(@as(u32, @sizeOf(ItemLooksFile.ItemLooks)), info.mDataSize);

    for (std.enums.values(ScriptABI.Hook)) |hook| try std.testing.expect(!info.HasHook(hook));
    try std.testing.expectEqual(@as(usize, 0), info.Handlers().len);
    try std.testing.expectEqual(@as(usize, 0), info.TimerLinks().len);
    try std.testing.expectEqual(@as(usize, 0), info.ActionLinks().len);
    try std.testing.expectEqual(@as(usize, 0), info.CodeTimerFns().len);

    const whole = ScriptExport.DataExports(WholeFile, "WholeFile", &.{}).info;
    try std.testing.expectEqual(@as(usize, 2), whole.Fields().len);
    try std.testing.expectEqualStrings("Weight", whole.Fields()[1].Name());
}

test "a data file's instances start at its defaults or as a copy, kept apart from a script's of the same struct" {
    var engine_context: EngineContext = .{};
    const keep_allocator = std.testing.allocator;
    const info = &ScriptExport.DataExports(WholeFile, "WholeFile", &.{}).info;

    try std.testing.expect(info.mNewInstance(&engine_context, &keep_allocator, 0, null));
    const first: *WholeFile = @ptrCast(@alignCast(info.mGetInstance(0).?));
    try std.testing.expectEqual(@as(f32, 5), first.Damage);
    first.Damage = 9;

    try std.testing.expect(info.mNewInstance(&engine_context, &keep_allocator, 1, first));
    const copy: *WholeFile = @ptrCast(@alignCast(info.mGetInstance(1).?));
    try std.testing.expectEqual(@as(f32, 9), copy.Damage);
    try std.testing.expect(copy != first);

    //the same struct as a script's variables has instances of its own, so id 0 isn't the data file's
    const AsScript = struct {
        Damage: f32 = 1,
        pub fn OnGameTick(_: *@This(), _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
            return .Continue;
        }
    };
    try std.testing.expect(ScriptExport.Exports(AsScript, "AsScript", &.{}).info.mGetInstance(0) == null);

    info.mFreeInstance(&engine_context, &keep_allocator, 1);
    try std.testing.expect(info.mGetInstance(1) == null);
    info.mFreeInstance(&engine_context, &keep_allocator, 0);
    info.mDeinit(&engine_context);
}

test "a new build of a data file keeps a field still in it by name, and starts a new or changed one at its default" {
    const old_info = &ScriptExport.DataExports(ItemLooksFile, "ItemLooks", &.{}).info;
    const new_info = &ScriptExport.DataExports(ItemLooksEdited, "ItemLooks", &.{}).info;

    var old_value: ItemLooksFile.ItemLooks = .{ .Damage = 12 };
    var new_value: ItemLooksEdited.ItemLooks = .{};
    ScriptValues.CarryOver(old_info, @ptrCast(&old_value), new_info, @ptrCast(&new_value));
    ScriptValues.ReleaseDropped(old_info, @ptrCast(&old_value), new_info);

    try std.testing.expectEqual(@as(f32, 12), new_value.Damage);
    try std.testing.expectEqual(@as(f32, 0.5), new_value.Icon);
    try std.testing.expectEqual(@as(u32, 2), new_value.Weight);
    try std.testing.expectEqual(@as(f32, 7), old_value.DamageAfterArmor(5));
}
