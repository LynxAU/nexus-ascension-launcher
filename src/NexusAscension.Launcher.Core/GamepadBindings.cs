using System.Text;

namespace NexusAscension.Launcher.Core;

/// <summary>Canonical controller action identifiers, default preset chords, glyph formatting, and addon config export.</summary>
public static class GamepadBindings
{
    public static readonly IReadOnlyList<string> ActionIds =
    [
        "las1", "las2", "las3", "las4",
        "las5", "las6", "las7", "las8",
        "innate", "potion", "gadget", "quest_path",
        "interact", "jump", "dash", "vacuum",
        "mount", "path",
        "target_enemy", "target_friend", "autorun", "map", "menu",
    ];

    static readonly Dictionary<string, string> StandardDefaults = new(StringComparer.Ordinal)
    {
        ["las1"] = "RT+X",
        ["las2"] = "RT+Y",
        ["las3"] = "RT+B",
        ["las4"] = "RT+A",
        ["las5"] = "LT+X",
        ["las6"] = "LT+Y",
        ["las7"] = "LT+B",
        ["las8"] = "LT+A",
        ["innate"] = "DUp",
        ["potion"] = "DLeft",
        ["gadget"] = "DRight",
        ["quest_path"] = "DDown",
        ["interact"] = "X",
        ["jump"] = "A",
        ["dash"] = "B",
        ["vacuum"] = "Y",
        ["mount"] = "LT+DUp",
        ["path"] = "LT+DDown",
        ["target_enemy"] = "RB",
        ["target_friend"] = "LB",
        ["autorun"] = "L3",
        ["map"] = "View",
        ["menu"] = "Menu",
    };

    static readonly Dictionary<string, string> EsoDefaults = new(StringComparer.Ordinal)
    {
        ["las1"] = "X",
        ["las2"] = "Y",
        ["las3"] = "B",
        ["las4"] = "RB",
        ["las5"] = "Bar2+X",
        ["las6"] = "Bar2+Y",
        ["las7"] = "Bar2+B",
        ["las8"] = "Bar2+RB",
        ["innate"] = "RT+A",
        ["potion"] = "LT+X",
        ["gadget"] = "LT+Y",
        ["quest_path"] = "LT+B",
        ["interact"] = "DDown",
        ["jump"] = "A",
        ["dash"] = "RT+B",
        ["vacuum"] = "DRight",
        ["mount"] = "DUp",
        ["path"] = "LT+A",
        ["target_enemy"] = "LB",
        ["target_friend"] = "RT+LB",
        ["autorun"] = "L3",
        ["map"] = "View",
        ["menu"] = "Menu",
    };

    static readonly Dictionary<string, Dictionary<string, string>> GlyphTokens = new(StringComparer.Ordinal)
    {
        [GamepadGlyphs.Xbox] = new(StringComparer.OrdinalIgnoreCase)
        {
            ["A"] = "A", ["B"] = "B", ["X"] = "X", ["Y"] = "Y",
            ["LB"] = "LB", ["RB"] = "RB", ["LT"] = "LT", ["RT"] = "RT",
            ["L3"] = "L3", ["R3"] = "R3", ["View"] = "VIEW", ["Menu"] = "MENU",
            ["Touchpad"] = "VIEW", ["DUp"] = "D-UP", ["DDown"] = "D-DN", ["DLeft"] = "D-LT", ["DRight"] = "D-RT",
            ["Bar2"] = "BAR2",
        },
        [GamepadGlyphs.PlayStation] = new(StringComparer.OrdinalIgnoreCase)
        {
            ["A"] = "X", ["B"] = "O", ["X"] = "SQ", ["Y"] = "TR",
            ["LB"] = "L1", ["RB"] = "R1", ["LT"] = "L2", ["RT"] = "R2",
            ["L3"] = "L3", ["R3"] = "R3", ["View"] = "PAD", ["Menu"] = "OPT",
            ["Touchpad"] = "PAD", ["DUp"] = "D-UP", ["DDown"] = "D-DN", ["DLeft"] = "D-LT", ["DRight"] = "D-RT",
            ["Bar2"] = "BAR2",
        },
        [GamepadGlyphs.Nintendo] = new(StringComparer.OrdinalIgnoreCase)
        {
            ["A"] = "B", ["B"] = "A", ["X"] = "Y", ["Y"] = "X",
            ["LB"] = "L", ["RB"] = "R", ["LT"] = "ZL", ["RT"] = "ZR",
            ["L3"] = "L3", ["R3"] = "R3", ["View"] = "-", ["Menu"] = "+",
            ["Touchpad"] = "-", ["DUp"] = "D-UP", ["DDown"] = "D-DN", ["DLeft"] = "D-LT", ["DRight"] = "D-RT",
            ["Bar2"] = "BAR2",
        },
    };

    public static IReadOnlyDictionary<string, string> DefaultBindings(string? preset) =>
        GamepadPresets.Normalize(preset) == GamepadPresets.Eso
            ? new Dictionary<string, string>(EsoDefaults, StringComparer.Ordinal)
            : new Dictionary<string, string>(StandardDefaults, StringComparer.Ordinal);

    public static Dictionary<string, string> EffectiveBindings(GamepadConfig config)
    {
        ArgumentNullException.ThrowIfNull(config);
        var result = new Dictionary<string, string>(DefaultBindings(config.Preset), StringComparer.Ordinal);
        if (config.CustomBindings is null)
            return result;

        foreach (string actionId in ActionIds)
        {
            if (config.CustomBindings.TryGetValue(actionId, out string? custom) && SanitizeChord(custom) is { Length: > 0 } clean)
                result[actionId] = clean;
        }
        return result;
    }

    public static string? SanitizeChord(string? chord)
    {
        if (string.IsNullOrWhiteSpace(chord))
            return null;
        string trimmed = chord.Trim();
        if (trimmed.Length > 32)
            return null;

        var parts = trimmed.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length is 0 or > 4)
            return null;

        var normalized = new List<string>(parts.Length);
        foreach (string p in parts)
        {
            if (NormalizeToken(p) is not { } canonical)
                return null;
            normalized.Add(canonical);
        }
        return string.Join('+', normalized);
    }

    static string? NormalizeToken(string token) => token.Trim().ToLowerInvariant() switch
    {
        "a" => "A",
        "b" => "B",
        "x" => "X",
        "y" => "Y",
        "lb" => "LB",
        "rb" => "RB",
        "lt" => "LT",
        "rt" => "RT",
        "l3" => "L3",
        "r3" => "R3",
        "view" or "back" or "select" => "View",
        "menu" or "start" or "options" => "Menu",
        "touchpad" or "pad" => "Touchpad",
        "dup" or "d-up" => "DUp",
        "ddown" or "d-dn" or "d-down" => "DDown",
        "dleft" or "d-lt" or "d-left" => "DLeft",
        "dright" or "d-rt" or "d-right" => "DRight",
        "bar2" => "Bar2",
        _ => null,
    };

    /// <summary>Formats a canonical chord into ASCII-safe glyph labels supported by WildStar bitmap fonts.</summary>
    public static string FormatChord(string? resolvedGlyphStyle, string? canonicalChord)
    {
        if (string.IsNullOrWhiteSpace(canonicalChord))
            return "";
        string style = GamepadGlyphs.Normalize(resolvedGlyphStyle);
        if (style == GamepadGlyphs.Auto)
            style = GamepadGlyphs.Xbox;

        Dictionary<string, string> table = GlyphTokens[style];
        string[] parts = canonicalChord.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        for (int i = 0; i < parts.Length; i++)
        {
            if (table.TryGetValue(parts[i], out string? mapped))
                parts[i] = mapped;
        }
        return string.Join('+', parts);
    }
}

/// <summary>Generates <c>addons/NexusGamepad/NexusGamepadSettings.lua</c> from launcher settings.</summary>
public static class GamepadSettingsLua
{
    public static string Render(GamepadConfig config, string? detectedGlyphs)
    {
        ArgumentNullException.ThrowIfNull(config);
        config.Normalize();

        string effectiveGlyphs = GamepadGlyphs.ResolveEffective(config.GlyphStyle, detectedGlyphs);
        string preset = GamepadPresets.Normalize(config.Preset);
        Dictionary<string, string> bindings = GamepadBindings.EffectiveBindings(config);

        var sb = new StringBuilder();
        sb.AppendLine("-- Generated by Nexus Ascension Launcher. Updated automatically when Settings or Play deploys addons.");
        sb.AppendLine("NexusGamepad_LauncherConfig = {");
        sb.AppendLine($"\tenabled = {(config.Enabled ? "true" : "false")},");
        sb.AppendLine($"\tglyphs = {LuaString(effectiveGlyphs)},");
        sb.AppendLine($"\tpreset = {LuaString(preset)},");
        sb.AppendLine($"\tshowUtilityBar = {(config.ShowUtilityBar ? "true" : "false")},");
        sb.AppendLine("\tbindings = {");
        foreach (string actionId in GamepadBindings.ActionIds)
        {
            string value = bindings.GetValueOrDefault(actionId, "");
            sb.AppendLine($"\t\t{actionId} = {LuaString(value)},");
        }
        sb.AppendLine("\t},");
        sb.AppendLine("}");
        return sb.ToString();
    }

    static string LuaString(string value)
    {
        var sb = new StringBuilder(value.Length + 2);
        sb.Append('"');
        foreach (char c in value)
        {
            if (c is '~' or '`')
                continue;
            switch (c)
            {
                case '\\': sb.Append(@"\\"); break;
                case '"': sb.Append("\\\""); break;
                case '\n': sb.Append(@"\n"); break;
                case '\r': sb.Append(@"\r"); break;
                case '\t': sb.Append(@"\t"); break;
                default:
                    if (!char.IsControl(c))
                        sb.Append(c);
                    break;
            }
        }
        sb.Append('"');
        return sb.ToString();
    }
}
