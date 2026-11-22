//! A names panel, in the editor's own UI: a floating window with a row per bit of a name set (Core/LayerNames.zig), its
//! number and a text field with its name, opened from the Project menu. One for the collision layers, one for the light
//! channels. A name is kept when Enter is pressed or the field is left (its TextSubmitted, OnUIEvent). An emptied name
//! goes back to the bit's number. The fields are given the names again whenever they change, a project opened or a name
//! cut short
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const UIManager = @import("../UI/UIManager.zig");
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutItemComponent = EntityComponents.LayoutItemComponent;
const TextComponent = EntityComponents.TextComponent;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;

/// Which name set a panel shows, and how
pub const Config = struct {
    /// the EngineContext field the names are kept in
    Field: []const u8,
    /// the window's title
    Title: []const u8,
    /// what a row's number is called: "Layer" for "Layer 3"
    RowLabel: []const u8,
    /// where the window opens, from the middle of the editor UI, and how big it is
    At: Vec2(f32),
    Size: Vec2(f32),
};

/// The Collision Layer Names panel
pub const CollisionLayersPanel = LayerNamesPanel(.{
    .Field = "mCollisionLayers",
    .Title = "Collision Layer Names",
    .RowLabel = "Layer",
    .At = .{ .x = -150, .y = 100 },
    .Size = .{ .x = 340, .y = 460 },
});

/// The Light Channel Names panel
pub const LightChannelsPanel = LayerNamesPanel(.{
    .Field = "mLightChannels",
    .Title = "Light Channel Names",
    .RowLabel = "Channel",
    .At = .{ .x = -110, .y = 60 },
    .Size = .{ .x = 340, .y = 320 },
});

/// How wide a row's number is
const NUMBER_WIDTH: f32 = 80;

pub fn LayerNamesPanel(comptime config: Config) type {
    const Names = @FieldType(EngineContext, config.Field);
    return struct {
        const Self = @This();

        mWindow: Entity = .uninit,
        /// Each bit's text field's text, which TextSubmitted is sent from, in bit order
        mFields: [Names.COUNT]Entity = @splat(.uninit),
        /// The names the fields were last given (mVersion)
        mShownVersion: ?u32 = null,

        fn NamesOf(engine_context: *EngineContext) *Names {
            return &@field(engine_context, config.Field);
        }

        /// Builds the window, closed, at the top of `scene`
        pub fn Build(engine_context: *EngineContext, scene: Scene) !Self {
            const zone = Tracy.ZoneInit("LayerNamesPanel::Build", @src());
            defer zone.Deinit();
            const window = try Widgets.FloatingWindow(engine_context, scene, config.Title, config.Size, config.At);
            var self = Self{ .mWindow = window.Window };

            const names = NamesOf(engine_context);
            for (&self.mFields, 0..) |*field, layer| {
                const row = try Widgets.Row(engine_context, .{ .Entity = window.Content });
                row.GetComponentMut(LayoutItemComponent).?.mWidth = .{ .Fill = 1 };
                var number: [32]u8 = undefined;
                const shown_number = try Widgets.Label(engine_context, .{ .Entity = row }, try std.fmt.bufPrint(&number, "{s} {d}", .{ config.RowLabel, layer + 1 }));
                shown_number.GetComponentMut(LayoutItemComponent).?.mWidth = .{ .Fixed = NUMBER_WIDTH };
                const text_field = try Widgets.TextField(engine_context, .{ .Entity = row }, names.GetName(layer));
                field.* = UIManager.LabelOf(text_field).?;
            }
            self.mShownVersion = names.mVersion;

            try WidgetActions.CloseWindow(engine_context, self.mWindow);
            return self;
        }

        pub fn IsOpen(self: Self) bool {
            return WidgetActions.IsWindowOpen(self.mWindow);
        }

        /// Opens the window in front of the others, or closes it
        pub fn Toggle(self: Self, engine_context: *EngineContext) !void {
            try WidgetActions.ToggleWindow(engine_context, self.mWindow);
        }

        /// Once a frame, before layout, while it is open: the fields given the names again if they have changed
        pub fn Update(self: *Self, engine_context: *EngineContext) !void {
            const zone = Tracy.ZoneInit("LayerNamesPanel::Update", @src());
            defer zone.Deinit();
            if (!self.IsOpen()) return;
            const names = NamesOf(engine_context);
            if (self.mShownVersion == names.mVersion) return;
            for (self.mFields, 0..) |field, layer| try WidgetActions.SetText(engine_context, field, names.GetName(layer));
            self.mShownVersion = names.mVersion;
        }

        /// One of the frame's UI events: a field's name kept renames its bit
        pub fn OnUIEvent(self: *Self, engine_context: *EngineContext, event: EntityUIEvent) !void {
            const submitted = switch (event.mEvent) {
                .TextSubmitted => |e| e.mTarget,
                else => return,
            };
            //one event per entity in the chain: the field's own
            if (event.mEntity.mID != submitted.mID or event.mEntity.mManager != submitted.mManager) return;
            for (self.mFields, 0..) |field, layer| {
                if (field.mID != submitted.mID or field.mManager != submitted.mManager) continue;
                const text = field.GetComponent(TextComponent) orelse return;
                NamesOf(engine_context).SetName(layer, text.mText.items);
                //what was typed may not be what was kept (emptied, cut short), so the field is shown the name again
                self.mShownVersion = null;
                return;
            }
        }
    };
}
