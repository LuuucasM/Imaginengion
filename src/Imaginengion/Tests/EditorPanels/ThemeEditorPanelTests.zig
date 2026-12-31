//! The theme editor window (EditorPanels/ThemeEditorPanel.zig) and the theme file it writes (ThemeAsset.ToJson): a theme
//! written and read back the same, options ticked and changed showing on what is styled by the theme straight away, the
//! file only written by Save, an edit thrown away by closing, styles added, duplicated, renamed and deleted, another theme
//! kept from opening over edits, and a file changed on disk caught up with. Also a StyleComponent's dropdown of its theme's
//! styles in the Components panel, which the window's changes show in. The theme files are real ones, in a temporary
//! folder. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const ThemeAsset = @import("../../ECSComponents/AComponents.zig").ThemeAsset;
const ThemeEditorPanel = @import("../../EditorPanels/ThemeEditorPanel.zig");
const ComponentsPanel = @import("../../EditorPanels/ComponentsPanel.zig");
const Widgets = @import("../../UI/Widgets.zig");
const StyleSystem = @import("../../UI/StyleSystem.zig");
const UIManager = @import("../../UI/UIManager.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const PointerDroppedEvent = @import("../../Events/PointerEventData.zig").PointerDroppedEvent;
const EngineFiles = @import("../../GameBuild/EngineFiles.zig");
const Vec4 = @import("../../Math/MathTypes.zig").Vec4;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const AttribComponent = EntityComponents.AttribComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const SelectedTag = EntityComponents.SelectedTag;
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const StyleComponent = @import("../../ECSComponents/UIComponents.zig").StyleComponent;
const ScrollComponent = @import("../../ECSComponents/UIComponents.zig").ScrollComponent;

/// With no font: reading a theme's file starts loading its fonts, which need the GPU
const THEME =
    \\{ "Styles": {
    \\    "Button": { "Background": { "Normal": [0.25, 0.5, 0.75, 1], "Hovered": [1, 0, 0, 0.5] }, "CornerRadius": 4 },
    \\    "Title \"big\"": { "Text": { "Normal": [1, 1, 1, 1] }, "FontSize": 45.5 },
    \\    "Empty": {}
    \\} }
;

/// What the save notice would say, counted
const Notice = struct {
    mShown: usize = 0,

    pub fn Show(self: *Notice, _: *EngineContext, comptime _: []const u8, _: anytype) !void {
        self.mShown += 1;
    }
};

const TestEditor = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,
    mPanel: ThemeEditorPanel = .{},
    mNotice: Notice = .{},
    /// a quad in the game styled by theme.imtheme's Button
    mButton: Entity = undefined,

    fn Init() !*TestEditor {
        const self = try std.heap.page_allocator.create(TestEditor);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mTmpDir = std.testing.tmpDir(.{}) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        for (engine_context.Worlds()) |world| try world.Init(engine_context);
        const ui_scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mPanel = try ThemeEditorPanel.Build(engine_context, ui_scene);

        try self.Write("theme.imtheme", THEME);
        const level = try engine_context.mGameWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mButton = try level.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try self.mButton.AddComponent(engine_context, ShapeComponent{});
        _ = try self.mButton.AddComponent(engine_context, SurfaceComponent{});
        try UIManager.Style(engine_context, self.mButton, "Button");
        UIManager.GetUIComponentMut(self.mButton, StyleComponent).?.mTheme = try self.Handle("theme.imtheme");
        return self;
    }

    fn Deinit(self: *TestEditor) void {
        const engine_context = self.mEngineContext;
        self.mPanel.Deinit(engine_context);
        for (engine_context.Worlds()) |world| world.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn Io(self: *TestEditor) std.Io {
        return self.mEngineContext._Internal.ThreadPool.io();
    }

    fn Write(self: *TestEditor, name: []const u8, text: []const u8) !void {
        try self.mTmpDir.dir.writeFile(self.Io(), .{ .sub_path = name, .data = text });
    }

    fn Read(self: *TestEditor, name: []const u8) ![]const u8 {
        return try self.mTmpDir.dir.readFileAlloc(self.Io(), name, self.mEngineContext.Scratch(), .unlimited);
    }

    fn Handle(self: *TestEditor, name: []const u8) !AssetHandle {
        const abs_path = try self.mTmpDir.dir.realPathFileAlloc(self.Io(), name, self.mEngineContext.Scratch());
        return try self.mEngineContext.mAssetManager.GetAssetHandle(self.mEngineContext, .{ .File = .{ .rel_path = abs_path, .path_type = .Abs } });
    }

    fn Open(self: *TestEditor, name: []const u8) !void {
        try self.mPanel.Open(self.mEngineContext, try self.Handle(name), &self.mNotice);
        try self.Frame();
    }

    /// A frame of the editor: the window, the style pass on the game's world, then the assets' end of frame
    fn Frame(self: *TestEditor) !void {
        const engine_context = self.mEngineContext;
        try self.mPanel.Update(engine_context, &self.mNotice);
        const no_theme: ThemeAsset = .{};
        const style_system = &engine_context.mGameWorld.mUIManager.mStyleSystem;
        const restyle_all = style_system.ThemesReread(engine_context);
        try engine_context.mSystems.RunSystem(StyleSystem.Update, engine_context, .{ style_system, &no_theme, null, AssetHandle.uninit, restyle_all });
        try engine_context.mAssetManager.ClearFileChanged(engine_context);
        try engine_context.mAssetManager.ProcessDestroyedAssets(engine_context);
    }

    fn ControlOf(self: *TestEditor, option: ThemeEditorPanel.Option, is: @FieldType(ThemeEditorPanel.Control, "Is")) !Entity {
        for (self.mPanel.mControls.items) |control| {
            if (control.Is == is and std.meta.eql(control.Option, option)) return control.Entity;
        }
        return error.TestNoControl;
    }

    fn Changed(self: *TestEditor, widget: Entity) !void {
        try self.mPanel.OnUIEvent(self.mEngineContext, .{ .mEntity = widget, .mEvent = .{ .ValueChanged = .{ .mTarget = widget } } });
    }

    fn Tick(self: *TestEditor, option: ThemeEditorPanel.Option, ticked: bool) !void {
        const box = try self.ControlOf(option, .Tick);
        try box.SetTag(self.mEngineContext, SelectedTag, ticked);
        try self.Changed(box);
        try self.Frame();
    }

    fn PickColor(self: *TestEditor, option: ThemeEditorPanel.Option, color: Vec4(f32)) !void {
        const field = try self.ControlOf(option, .Value);
        WidgetActions.ShowColor(field, color);
        try self.Changed(field);
        try self.Frame();
    }

    fn TypeName(self: *TestEditor, name: []const u8) !void {
        const field = self.mPanel.mName;
        try WidgetActions.SetText(self.mEngineContext, field, name);
        try self.mPanel.OnUIEvent(self.mEngineContext, .{ .mEntity = field, .mEvent = .{ .TextSubmitted = .{ .mTarget = field } } });
        try self.Frame();
    }

    fn Click(self: *TestEditor, entity: Entity) !void {
        try self.mPanel.OnLeftClick(self.mEngineContext, entity);
        try self.Frame();
    }

    fn ExpectStyles(self: *TestEditor, names: []const []const u8) !void {
        try std.testing.expectEqual(names.len, self.mPanel.mTheme.mStyles.count());
        try std.testing.expectEqual(names.len, self.mPanel.mRows.items.len);
        for (names, self.mPanel.mTheme.mStyles.keys(), self.mPanel.mRows.items) |name, kept, row| {
            try std.testing.expectEqualStrings(name, kept);
            try std.testing.expectEqualStrings(name, UIManager.LabelOf(row).?.GetComponent(TextComponent).?.mText.items);
        }
    }

    fn ButtonColor(self: *TestEditor) Vec4(f32) {
        return self.mButton.GetComponent(SurfaceComponent).?.mTexOptions.mColor;
    }
};

const NORMAL = ThemeEditorPanel.Option{ .Color = .{ .Part = .Background, .State = .Normal } };
const PRESSED = ThemeEditorPanel.Option{ .Color = .{ .Part = .Background, .State = .Pressed } };
const BLUE = Vec4(f32){ .x = 0.25, .y = 0.5, .z = 0.75, .w = 1 };
const GREEN = Vec4(f32){ .x = 0, .y = 1, .z = 0, .w = 1 };

test "a theme is written with only what it sets, and reads back the same" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    const keep_allocator = engine_context.Keep();

    var theme: ThemeAsset = .{};
    defer theme.Deinit(engine_context, keep_allocator);
    try theme.FromJson(engine_context, keep_allocator, THEME);
    theme.mStyles.values()[1].Font = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = EngineFiles.DEFAULT_FONT, .path_type = .Eng } });
    const text = try theme.ToJson(engine_context.Scratch());
    try std.testing.expect(std.mem.indexOf(u8, text, "\"Normal\": [0.25, 0.5, 0.75, 1]") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Pressed") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "BorderWidth") == null);

    var again: ThemeAsset = .{};
    defer again.Deinit(engine_context, keep_allocator);
    try again.FromJson(engine_context, keep_allocator, text);
    try std.testing.expectEqual(3, again.mStyles.count());
    for (theme.mStyles.keys(), theme.mStyles.values(), again.mStyles.keys(), again.mStyles.values()) |name, style, name_again, style_again| {
        try std.testing.expectEqualStrings(name, name_again);
        try std.testing.expect(std.meta.eql(style.Background, style_again.Background) and std.meta.eql(style.Text, style_again.Text));
        try std.testing.expectEqual(style.Font.mID, style_again.Font.mID);
        try std.testing.expectEqual(style.FontSize, style_again.FontSize);
        try std.testing.expectEqual(style.CornerRadius, style_again.CornerRadius);
    }

    //what New Theme writes
    const empty = try (ThemeAsset{}).ToJson(engine_context.Scratch());
    var none: ThemeAsset = .{};
    defer none.Deinit(engine_context, keep_allocator);
    try none.FromJson(engine_context, keep_allocator, empty);
    try std.testing.expectEqual(0, none.mStyles.count());
}

test "edits show straight away, and only Save writes them to the file" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    try editor.Open("theme.imtheme");
    try std.testing.expect(editor.mPanel.IsOpen());
    try editor.ExpectStyles(&.{ "Button", "Title \"big\"", "Empty" });
    try std.testing.expectEqual(BLUE, editor.ButtonColor());
    //what it has is ticked and has a field, what it hasn't neither
    try std.testing.expect((try editor.ControlOf(NORMAL, .Tick)).HasComponent(SelectedTag));
    try std.testing.expect(!(try editor.ControlOf(PRESSED, .Tick)).HasComponent(SelectedTag));
    try std.testing.expectError(error.TestNoControl, editor.ControlOf(PRESSED, .Value));

    try editor.PickColor(NORMAL, GREEN);
    try std.testing.expectEqual(GREEN, editor.ButtonColor());
    try std.testing.expect(editor.mPanel.mModified);
    try std.testing.expectEqualStrings(THEME, try editor.Read("theme.imtheme"));

    //a state starts as the color it was showing already, a size as something to see
    try editor.Tick(PRESSED, true);
    try std.testing.expectEqual(GREEN, WidgetActions.ColorOf(try editor.ControlOf(PRESSED, .Value)));
    try editor.Tick(.{ .Size = .BorderWidth }, true);
    const width = try editor.ControlOf(.{ .Size = .BorderWidth }, .Value);
    width.GetComponentMut(AttribComponent).?.mData.SetFromFloat(3);
    try editor.Changed(width);
    try editor.Tick(.{ .Size = .CornerRadius }, false);

    try editor.mPanel.Save(engine_context);
    try std.testing.expect(!editor.mPanel.mModified);
    var saved: ThemeAsset = .{};
    defer saved.Deinit(engine_context, engine_context.Keep());
    try saved.FromJson(engine_context, engine_context.Keep(), try editor.Read("theme.imtheme"));
    const button = saved.GetStyle("Button").?;
    try std.testing.expectEqual(GREEN, button.Background.Normal.?);
    try std.testing.expectEqual(GREEN, button.Background.Pressed.?);
    try std.testing.expectEqual(3, button.BorderWidth.?);
    try std.testing.expect(button.CornerRadius == null);
    try std.testing.expectEqual(3, saved.mStyles.count());

    //back to what was saved by hand is nothing to save
    try editor.PickColor(NORMAL, BLUE);
    try std.testing.expect(editor.mPanel.mModified);
    try editor.PickColor(NORMAL, GREEN);
    try std.testing.expect(!editor.mPanel.mModified);
}

test "a font is dropped on its field, and cleared" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    const panel = &editor.mPanel;
    try editor.Open("theme.imtheme");

    const tile = try panel.mWindow.GetComponent(EntityComponents.EntitySceneComponent).?.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try tile.AddComponent(engine_context, try FileRefComponent.Init(tile.KeepFor(FileRefComponent), EngineFiles.DEFAULT_FONT, .Eng));
    const dropped = PointerDroppedEvent{ .mSource = tile, .mPosition = .{ .x = 0, .y = 0, .z = 0 } };
    //only on the font's own box
    try panel.OnDrop(engine_context, panel.mName, dropped);
    try std.testing.expect(!panel.mModified);
    try panel.OnDrop(engine_context, panel.mFont, dropped);
    try editor.Frame();
    try std.testing.expect(panel.mTheme.GetStyle("Button").?.Font.IsIDValid());
    try std.testing.expectEqualStrings(std.fs.path.basename(EngineFiles.DEFAULT_FONT), UIManager.LabelOf(panel.mFont).?.GetComponent(TextComponent).?.mText.items);
    try std.testing.expect(std.mem.indexOf(u8, try panel.mTheme.ToJson(engine_context.Scratch()), EngineFiles.DEFAULT_FONT) != null);

    try editor.Click(panel.mClearFont);
    try std.testing.expect(!panel.mTheme.GetStyle("Button").?.Font.IsIDValid());
    try std.testing.expect(!panel.mModified);
}

test "closing the window without saving puts the theme back" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    try editor.Open("theme.imtheme");
    try editor.PickColor(NORMAL, GREEN);
    try std.testing.expectEqual(GREEN, editor.ButtonColor());

    try WidgetActions.CloseWindow(engine_context, editor.mPanel.mWindow);
    try editor.Frame();
    try editor.Frame();
    try std.testing.expectEqual(1, editor.mNotice.mShown);
    try std.testing.expectEqual(BLUE, editor.ButtonColor());
    try std.testing.expectEqualStrings(THEME, try editor.Read("theme.imtheme"));

    //and it opens again as the file has it
    try editor.Open("theme.imtheme");
    try std.testing.expect(!editor.mPanel.mModified);
    try std.testing.expectEqual(BLUE, WidgetActions.ColorOf(try editor.ControlOf(NORMAL, .Value)));
}

test "styles are added, named, duplicated and deleted" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const panel = &editor.mPanel;
    try editor.Open("theme.imtheme");

    //a new one is picked with nothing ticked, its name waiting to be typed
    try editor.Click(panel.mAdd);
    try editor.ExpectStyles(&.{ "Button", "Title \"big\"", "Empty", "NewStyle" });
    try std.testing.expect(UIManager.Of(panel.mName).mFocusSystem.Focused().?.Eq(panel.mName));
    for (panel.mControls.items) |control| try std.testing.expect(control.Is == .Tick and !control.Entity.HasComponent(SelectedTag));
    //its first color is one nobody would pick
    try editor.Tick(NORMAL, true);
    try std.testing.expectEqual(ThemeEditorPanel.UNPICKED_COLOR, WidgetActions.ColorOf(try editor.ControlOf(NORMAL, .Value)));

    //a name another has, or none at all, isn't kept
    try editor.TypeName("Button");
    try std.testing.expectEqualStrings("NewStyle", panel.mName.GetComponent(TextComponent).?.mText.items);
    try editor.TypeName("  ");
    try editor.TypeName(" Retry ");
    try editor.ExpectStyles(&.{ "Button", "Title \"big\"", "Empty", "Retry" });
    try std.testing.expectEqualStrings("Retry", panel.mName.GetComponent(TextComponent).?.mText.items);

    //the row right clicked is duplicated, not the one picked
    panel.OnRightClick(panel.mRows.items[0]);
    try editor.Click(panel.mDuplicate);
    try editor.ExpectStyles(&.{ "Button", "Title \"big\"", "Empty", "Retry", "Button2" });
    try std.testing.expectEqual(BLUE, WidgetActions.ColorOf(try editor.ControlOf(NORMAL, .Value)));

    //deleting one before the picked one leaves it picked
    panel.OnRightClick(panel.mRows.items[1]);
    try editor.Click(panel.mDelete);
    try editor.ExpectStyles(&.{ "Button", "Empty", "Retry", "Button2" });
    try std.testing.expectEqual(3, panel.mPicked);
    try std.testing.expectEqual(3, panel.mShownStyle.?);

    //down to none, and up again
    while (panel.mRows.items.len > 0) {
        panel.OnRightClick(panel.mRows.items[0]);
        try editor.Click(panel.mDelete);
    }
    try std.testing.expect(panel.mShownStyle == null and panel.mControls.items.len == 0);
    try editor.Click(panel.mAdd);
    try editor.ExpectStyles(&.{"NewStyle"});
}

test "another theme opens in the window's place, but not over edits that aren't saved" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    try editor.Write("other.imtheme", "{ \"Styles\": {} }");
    try editor.Open("theme.imtheme");
    try editor.PickColor(NORMAL, GREEN);
    try editor.Open("other.imtheme");
    try std.testing.expectEqualStrings("theme", editor.mPanel.Name());
    try std.testing.expectEqual(1, editor.mNotice.mShown);
    try std.testing.expect(editor.mPanel.mModified);

    try editor.mPanel.Save(editor.mEngineContext);
    try editor.Open("other.imtheme");
    try std.testing.expectEqualStrings("other", editor.mPanel.Name());
    try editor.ExpectStyles(&.{});
}

/// The button's StyleComponent as the Components panel shows it
const StyleRows = struct {
    mEditor: *TestEditor,
    mPanel: ComponentsPanel,

    fn Init(editor: *TestEditor) !StyleRows {
        const engine_context = editor.mEngineContext;
        const page = try editor.mPanel.mWindow.GetComponent(EntityComponents.EntitySceneComponent).?.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
        return .{ .mEditor = editor, .mPanel = try ComponentsPanel.Build(engine_context, page) };
    }

    fn Update(self: *StyleRows) !void {
        try self.mPanel.Update(self.mEditor.mEngineContext, .{ .entity = self.mEditor.mButton });
    }

    /// The row `from_last` before the last one, which is the dropdown's: 1 is the note over it, if there is one
    fn Row(self: *StyleRows, from_last: usize) Entity {
        const index = comptime for (ComponentsPanel.ENTITY_COMPONENTS, 0..) |component_type, i| {
            if (component_type == StyleComponent) break i;
        } else unreachable;
        var rows: [8]Entity = undefined;
        var count: usize = 0;
        var children = self.mPanel.mEntityList.mSections[index].?.GetIterator(.Child);
        while (children.next()) |child| : (count += 1) rows[count] = child;
        return rows[count - 1 - from_last];
    }

    fn Dropdown(self: *StyleRows) Entity {
        var parts = self.Row(0).GetIterator(.Child);
        _ = parts.next().?; //its label
        return parts.next().?;
    }

    fn ExpectChoices(self: *StyleRows, names: []const []const u8) !void {
        var rows = WidgetActions.PopupOf(self.Dropdown()).?.GetIterator(.Child);
        for (names) |name| try std.testing.expectEqualStrings(name, UIManager.LabelOf(rows.next().?).?.GetComponent(TextComponent).?.mText.items);
        try std.testing.expect(rows.next() == null);
    }

    fn Pick(self: *StyleRows, index: usize) !void {
        const engine_context = self.mEditor.mEngineContext;
        try WidgetActions.TogglePopup(engine_context, self.Dropdown());
        var rows = WidgetActions.PopupOf(self.Dropdown()).?.GetIterator(.Child);
        for (0..index) |_| _ = rows.next().?;
        try WidgetActions.Choose(engine_context, rows.next().?);
        try engine_context.mEditorWorld.mUIManager.ProcessUIEvents(engine_context, .{});
        try self.Update();
        try self.mEditor.Frame();
    }

    fn Style(self: *StyleRows) []const u8 {
        return UIManager.GetUIComponent(self.mEditor.mButton, StyleComponent).?.mStyle.items;
    }
};

test "a StyleComponent's style is picked from its theme's, as the theme window has them now" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    var rows = try StyleRows.Init(editor);
    defer rows.mPanel.Deinit(engine_context.ProgramKeep());
    try rows.Update();
    try rows.ExpectChoices(&.{ "Button", "Title \"big\"", "Empty" });
    try std.testing.expectEqual(0, WidgetActions.ChosenIndex(rows.Dropdown()).?);
    const root = rows.mPanel.mEntityList.mRoot.?;
    try rows.Update();
    try std.testing.expect(root.Eq(rows.mPanel.mEntityList.mRoot.?));

    //picking one styles the entity by it
    try rows.Pick(2);
    try std.testing.expectEqualStrings("Empty", rows.Style());

    //one added in the theme window is there to pick, saved or not
    try editor.Open("theme.imtheme");
    try editor.Click(editor.mPanel.mAdd);
    try editor.TypeName("Retry");
    try editor.Tick(NORMAL, true);
    try rows.Update();
    try rows.ExpectChoices(&.{ "Button", "Title \"big\"", "Empty", "Retry" });
    try rows.Pick(3);
    try std.testing.expectEqualStrings("Retry", rows.Style());
    try std.testing.expectEqual(ThemeEditorPanel.UNPICKED_COLOR, editor.ButtonColor());

    //renamed there, the entity still has the old name: said, with nothing chosen, and kept until another is picked
    try editor.TypeName("Again");
    try rows.Update();
    try std.testing.expectEqualStrings("\"Retry\" isn't a style in the theme", rows.Row(1).GetComponent(TextComponent).?.mText.items);
    try std.testing.expect(WidgetActions.ChosenIndex(rows.Dropdown()) == null);
    try std.testing.expectEqualStrings("Retry", rows.Style());
    try rows.Pick(3);
    try std.testing.expectEqualStrings("Again", rows.Style());
}

test "a dropdown with a long list scrolls, a short one fits its choices" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    const parent = Widgets.Parent{ .Entity = editor.mPanel.mContent };
    const names: [Widgets.DROPDOWN_ROWS + 1][]const u8 = @splat("Choice");
    const long = WidgetActions.PopupOf(try Widgets.Dropdown(engine_context, parent, &names, 0)).?;
    try std.testing.expect(UIManager.HasUIComponent(long, ScrollComponent));
    const short = WidgetActions.PopupOf(try Widgets.Dropdown(engine_context, parent, names[1..], 0)).?;
    try std.testing.expect(!UIManager.HasUIComponent(short, ScrollComponent));
}

test "a file changed on disk shows in the window, which keeps edits that aren't saved" {
    const editor = try TestEditor.Init();
    defer editor.Deinit();
    const engine_context = editor.mEngineContext;
    try editor.Open("theme.imtheme");
    const asset_id = editor.mPanel.mFile.mID;
    const DiskChange = struct {
        fn Do(on: *TestEditor, context: *EngineContext, id: AssetHandle.Type, text: []const u8) !void {
            try on.Write("theme.imtheme", text);
            try context.mAssetManager.mEventManager.Insert(context.Keep(), .EndOfFrame, .{ .FileUpdate = .{ .mAssetID = id } });
            try on.Frame();
            try on.Frame();
        }
    };

    try DiskChange.Do(editor, engine_context, asset_id, "{ \"Styles\": { \"Button\": { \"Background\": { \"Normal\": [1, 1, 1, 1] } } } }");
    try editor.ExpectStyles(&.{"Button"});
    try std.testing.expect(!editor.mPanel.mModified);
    try std.testing.expectEqual(0, editor.mNotice.mShown);

    try editor.PickColor(NORMAL, GREEN);
    try DiskChange.Do(editor, engine_context, asset_id, THEME);
    try editor.ExpectStyles(&.{"Button"});
    try std.testing.expect(editor.mPanel.mModified);
    try std.testing.expectEqual(1, editor.mNotice.mShown);
    try std.testing.expectEqual(GREEN, editor.ButtonColor());

    //its own save read back changes nothing, also with an edit made since
    try editor.mPanel.Save(engine_context);
    const saved = try editor.Read("theme.imtheme");
    try editor.PickColor(NORMAL, BLUE);
    try DiskChange.Do(editor, engine_context, asset_id, saved);
    try std.testing.expect(editor.mPanel.mModified);
    try std.testing.expectEqual(BLUE, editor.ButtonColor());
    try std.testing.expectEqual(1, editor.mNotice.mShown);
}
