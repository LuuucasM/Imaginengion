# Draws the Content Browser's icons (EditorPanels/ContentBrowserPanel.zig, Icon) as 256 x 256 PNGs into
# src/Imaginengion/EngineAssets/textures/icons/, one per Icon value, named after it. Run it again after changing an icon,
# from the repository's folder:  powershell -File Tools/Icons/MakeIcons.ps1
#
# The look: a folder is a folder shape, a file a page with its corner folded. The colour says what the file is, one big
# white symbol and no text says which: textures green (a mountain), object files purple, scripts blue with the symbol in
# { } braces, enums grey (a list), data files olive (a table of named slots), audio orange (a note), fonts teal (Aa), themes pink (a palette), animations red (a
# film strip). The four object types have one symbol each, for their files and their scripts alike: an entity a cube, a
# scene stacked layers, a player a person, a game context a globe. A game event is a lightning bolt in braces.
# Windows only: it draws with System.Drawing.
param([string]$OutDir = "src/Imaginengion/EngineAssets/textures/icons")
Add-Type -AssemblyName System.Drawing

$Size = 256
function C([int]$r, [int]$g, [int]$b, [int]$a = 255) { [System.Drawing.Color]::FromArgb($a, $r, $g, $b) }
function Brush($color) { New-Object System.Drawing.SolidBrush $color }
function P([float]$x, [float]$y) { New-Object System.Drawing.PointF $x, $y }
function RoundPen($color, [float]$width) {
    $pen = New-Object System.Drawing.Pen $color, $width
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    $pen
}
function RoundRect([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc($x, $y, 2 * $r, 2 * $r, 180, 90)
    $path.AddArc($x + $w - 2 * $r, $y, 2 * $r, 2 * $r, 270, 90)
    $path.AddArc($x + $w - 2 * $r, $y + $h - 2 * $r, 2 * $r, 2 * $r, 0, 90)
    $path.AddArc($x, $y + $h - 2 * $r, 2 * $r, 2 * $r, 90, 90)
    $path.CloseFigure()
    $path
}
function CenteredText($g, [string]$text, [string]$family, [float]$size, [float]$x, [float]$y, [float]$w, [float]$h) {
    $font = New-Object System.Drawing.Font $family, $size, ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = 'Center'; $format.LineAlignment = 'Center'; $format.FormatFlags = 'NoWrap'
    $g.DrawString($text, $font, (Brush $White), (New-Object System.Drawing.RectangleF $x, $y, $w, $h), $format)
}

$White = C 255 255 255
$FolderColor = C 236 170 60
$EngineColor = C 80 140 220
$TextureColor = C 64 168 104
$ObjectColor = C 150 96 210
$ScriptColor = C 60 120 220
$EnumColor = C 112 122 142
$DataColor = C 128 140 52
$AudioColor = C 232 120 56
$FontColor = C 40 160 170
$ThemeColor = C 220 80 140
$AnimationColor = C 210 70 70

# --- shapes ---------------------------------------------------------------------------------------------------------

# a page with its top right corner folded, filled with `color`
function Page($g, $color) {
    $x = 44; $y = 20; $w = 168; $h = 216; $fold = 52; $r = 14
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc($x, $y, 2 * $r, 2 * $r, 180, 90)
    $path.AddLine($x + $w - $fold, $y, $x + $w, $y + $fold)
    $path.AddArc($x + $w - 2 * $r, $y + $h - 2 * $r, 2 * $r, 2 * $r, 0, 90)
    $path.AddArc($x, $y + $h - 2 * $r, 2 * $r, 2 * $r, 90, 90)
    $path.CloseFigure()
    $g.FillPath((Brush $color), $path)
    $g.FillPolygon((Brush (C 255 255 255 90)), @((P ($x + $w - $fold) $y), (P ($x + $w - $fold) ($y + $fold)), (P ($x + $w) ($y + $fold))))
}

function Folder($g, $color) {
    $tab = C ([int]($color.R * 0.8)) ([int]($color.G * 0.8)) ([int]($color.B * 0.8))
    $g.FillPath((Brush $tab), (RoundRect 24 52 96 50 12))
    $g.FillPath((Brush $color), (RoundRect 24 76 208 150 16))
}

# --- symbols, white, around (128, 140) ------------------------------------------------------------------------------

function Cube($g) {
    $g.FillPolygon((Brush $White), @((P 128 86), (P 174 110), (P 128 134), (P 82 110)))
    $g.FillPolygon((Brush (C 255 255 255 200)), @((P 82 110), (P 128 134), (P 128 190), (P 82 166)))
    $g.FillPolygon((Brush (C 255 255 255 150)), @((P 174 110), (P 128 134), (P 128 190), (P 174 166)))
}
function Layers($g) {
    $alphas = @(140, 200, 255)
    for ($k = 0; $k -lt 3; $k++) {
        $y = 92 + $k * 30
        $g.FillPolygon((Brush (C 255 255 255 $alphas[$k])), @((P 128 $y), (P 182 ($y + 24)), (P 128 ($y + 48)), (P 74 ($y + 24))))
    }
}
function Person($g) {
    $g.FillEllipse((Brush $White), 104, 80, 48, 48)
    $g.FillPath((Brush $White), (RoundRect 78 136 100 58 28))
}
function Globe($g) {
    $pen = RoundPen $White 10
    $g.DrawEllipse($pen, 76, 86, 104, 104)
    $g.DrawEllipse($pen, 106, 86, 44, 104)
    $g.DrawLine($pen, 80, 138, 176, 138)
    $g.DrawLine($pen, 128, 88, 128, 188)
}
function Bolt($g) {
    $g.FillPolygon((Brush $White), @((P 142 72), (P 88 146), (P 124 146), (P 110 204), (P 170 122), (P 132 122), (P 150 72)))
}

# a script's mark: `symbol` shrunk and held in big { } braces
function InBraces($g, [scriptblock]$symbol) {
    $state = $g.Save()
    $g.TranslateTransform(128, 140); $g.ScaleTransform(0.62, 0.62); $g.TranslateTransform(-128, -140)
    & $symbol $g
    $g.Restore($state)
    CenteredText $g '{' 'Consolas' 120 46 74 50 140
    CenteredText $g '}' 'Consolas' 120 160 74 50 140
}

# --- the icons, by the names of ContentBrowserPanel.Icon's values ---------------------------------------------------

$icons = [ordered]@{}
$icons['Back'] = {
    param($g)
    $g.FillPath((Brush (C 96 104 116)), (RoundRect 40 40 176 176 36))
    $pen = RoundPen $White 22
    $g.DrawLine($pen, 172, 128, 86, 128); $g.DrawLine($pen, 86, 128, 122, 92); $g.DrawLine($pen, 86, 128, 122, 164)
}
$icons['Folder'] = { param($g) Folder $g $FolderColor }
$icons['EngineAssets'] = {
    param($g)
    Folder $g $EngineColor
    $cx = 128; $cy = 152
    $pen = RoundPen $White 14
    for ($i = 0; $i -lt 8; $i++) {
        $a = $i * [math]::PI / 4
        $g.DrawLine($pen, $cx + 30 * [math]::Cos($a), $cy + 30 * [math]::Sin($a), $cx + 46 * [math]::Cos($a), $cy + 46 * [math]::Sin($a))
    }
    $g.FillEllipse((Brush $White), $cx - 34, $cy - 34, 68, 68)
    $g.FillEllipse((Brush $EngineColor), $cx - 14, $cy - 14, 28, 28)
}
$icons['Texture'] = {
    param($g)
    Page $g $TextureColor
    $g.FillEllipse((Brush $White), 140, 78, 34, 34)
    $g.FillPolygon((Brush $White), @((P 66 196), (P 112 120), (P 142 166), (P 160 144), (P 192 196)))
}
$icons['EntityFile'] = { param($g) Page $g $ObjectColor; Cube $g }
$icons['SceneFile'] = { param($g) Page $g $ObjectColor; Layers $g }
$icons['PlayerFile'] = { param($g) Page $g $ObjectColor; Person $g }
$icons['GameContextFile'] = { param($g) Page $g $ObjectColor; Globe $g }
$icons['Script'] = { param($g) Page $g $ScriptColor; CenteredText $g '{ }' 'Consolas' 72 44 76 168 120 }
$icons['EntityScript'] = { param($g) Page $g $ScriptColor; InBraces $g ${function:Cube} }
$icons['SceneScript'] = { param($g) Page $g $ScriptColor; InBraces $g ${function:Layers} }
$icons['PlayerScript'] = { param($g) Page $g $ScriptColor; InBraces $g ${function:Person} }
$icons['GameContextScript'] = { param($g) Page $g $ScriptColor; InBraces $g ${function:Globe} }
$icons['GameEvent'] = { param($g) Page $g $ScriptColor; InBraces $g ${function:Bolt} }
$icons['Enum'] = {
    param($g)
    Page $g $EnumColor
    for ($k = 0; $k -lt 3; $k++) {
        $y = 84 + $k * 40
        $g.FillEllipse((Brush $White), 72, $y + 8, 18, 18)
        $g.FillPath((Brush $White), (RoundRect 102 ($y + 9) 82 16 8))
    }
}
$icons['Data'] = {
    param($g)
    Page $g $DataColor
    $slot = RoundPen $White 8
    for ($k = 0; $k -lt 3; $k++) {
        $y = 84 + $k * 40
        $g.FillPath((Brush $White), (RoundRect 66 ($y + 9) 44 16 8))
        $g.DrawPath($slot, (RoundRect 122 ($y + 3) 68 28 8))
    }
}
$icons['Audio'] = {
    param($g)
    Page $g $AudioColor
    $g.FillEllipse((Brush $White), 74, 158, 44, 34); $g.FillEllipse((Brush $White), 138, 146, 44, 34)
    $stem = RoundPen $White 12
    $g.DrawLine($stem, 112, 172, 112, 86); $g.DrawLine($stem, 176, 160, 176, 74)
    $g.DrawLine((RoundPen $White 22), 112, 90, 176, 78)
}
$icons['Font'] = { param($g) Page $g $FontColor; CenteredText $g 'Aa' 'Georgia' 92 44 80 168 120 }
$icons['Theme'] = {
    param($g)
    Page $g $ThemeColor
    $g.FillEllipse((Brush $White), 64, 76, 128, 128)
    $dots = @((C 230 70 70), (C 240 190 50), (C 70 180 100), (C 70 120 230))
    $places = @(@(92, 104), @(136, 96), @(156, 138), @(100, 150))
    for ($i = 0; $i -lt 4; $i++) { $g.FillEllipse((Brush $dots[$i]), $places[$i][0], $places[$i][1], 26, 26) }
}
$icons['Animation'] = {
    param($g)
    Page $g $AnimationColor
    $g.FillPath((Brush $White), (RoundRect 70 86 116 100 10))
    $hole = Brush $AnimationColor
    for ($i = 0; $i -lt 4; $i++) { $g.FillRectangle($hole, 80 + $i * 26, 92, 14, 12); $g.FillRectangle($hole, 80 + $i * 26, 168, 14, 12) }
    $g.FillPolygon($hole, @((P 116 116), (P 116 156), (P 148 136)))
}

New-Item -ItemType Directory -Force $OutDir | Out-Null
foreach ($name in $icons.Keys) {
    $bitmap = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = 'AntiAlias'
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.Clear([System.Drawing.Color]::Transparent)
    & $icons[$name] $g
    $g.Dispose()
    $bitmap.Save((Join-Path $OutDir "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
}
"$($icons.Count) icons written to $OutDir"
