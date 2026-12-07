using System.Text.Json.Serialization;

namespace NexusAscension.Launcher.Core;

/// <summary>Controller button icon / label styles.</summary>
public static class GamepadGlyphs
{
    public const string Auto = "auto";
    public const string Xbox = "xbox";
    public const string PlayStation = "playstation";
    public const string Nintendo = "nintendo";

    public static readonly IReadOnlyList<string> All = [Auto, Xbox, PlayStation, Nintendo];

    public static string Normalize(string? value) => (value ?? "").Trim().ToLowerInvariant() switch
    {
        Xbox => Xbox,
        PlayStation or "ps" or "ps4" or "ps5" => PlayStation,
        Nintendo or "switch" => Nintendo,
        _ => Auto,
    };

    public static string DisplayName(string? value) => Normalize(value) switch
    {
        Xbox => "Xbox (A / B / X / Y)",
        PlayStation => "PlayStation (X / O / SQ / TR)",
        Nintendo => "Nintendo (B / A / Y / X)",
        _ => "Auto-detect",
    };

    /// <summary>Resolves <see cref="Auto"/> against a detected controller style, defaulting to Xbox.</summary>
    public static string ResolveEffective(string? configuredStyle, string? detectedStyle)
    {
        string normalized = Normalize(configuredStyle);
        if (normalized != Auto)
            return normalized;
        string detected = Normalize(detectedStyle);
        return detected == Auto ? Xbox : detected;
    }
}

/// <summary>Controller layout presets matching the NexusGamepad addon modes.</summary>
public static class GamepadPresets
{
    public const string Standard = "standard";
    public const string Eso = "eso";
    public const string Custom = "custom";

    public static readonly IReadOnlyList<string> All = [Standard, Eso, Custom];

    public static string Normalize(string? value) => (value ?? "").Trim().ToLowerInvariant() switch
    {
        Eso => Eso,
        Custom => Custom,
        _ => Standard,
    };

    public static string DisplayName(string? value) => Normalize(value) switch
    {
        Eso => "ESO (Bar Swap)",
        Custom => "Custom (In-Game)",
        _ => "Standard (3x4 Crossbar)",
    };
}

/// <summary>Opt-in controller / gamepad mode configuration persisted in config.json.</summary>
public sealed class GamepadConfig
{
    public bool Enabled { get; set; }

    public string GlyphStyle { get; set; } = GamepadGlyphs.Auto;

    public string Preset { get; set; } = GamepadPresets.Standard;

    public double CameraSensitivityX { get; set; } = 1.0;

    public double CameraSensitivityY { get; set; } = 1.0;

    public bool InvertCameraY { get; set; }

    public double LeftDeadzone { get; set; } = 0.14;

    public double RightDeadzone { get; set; } = 0.12;

    public bool OuterRingSprint { get; set; } = true;

    public double MenuCursorSpeed { get; set; } = 900.0;

    public bool ShowUtilityBar { get; set; } = true;

    public Dictionary<string, string> CustomBindings { get; set; } = new();

    public void Normalize()
    {
        GlyphStyle = GamepadGlyphs.Normalize(GlyphStyle);
        Preset = GamepadPresets.Normalize(Preset);
        CameraSensitivityX = ClampFinite(CameraSensitivityX, 0.2, 3.0, 1.0);
        CameraSensitivityY = ClampFinite(CameraSensitivityY, 0.2, 3.0, 1.0);
        LeftDeadzone = ClampFinite(LeftDeadzone, 0.05, 0.40, 0.14);
        RightDeadzone = ClampFinite(RightDeadzone, 0.05, 0.40, 0.12);
        MenuCursorSpeed = ClampFinite(MenuCursorSpeed, 250.0, 2200.0, 900.0);
        CustomBindings ??= new();
    }

    public GamepadConfig Clone() => new()
    {
        Enabled = Enabled,
        GlyphStyle = GlyphStyle,
        Preset = Preset,
        CameraSensitivityX = CameraSensitivityX,
        CameraSensitivityY = CameraSensitivityY,
        InvertCameraY = InvertCameraY,
        LeftDeadzone = LeftDeadzone,
        RightDeadzone = RightDeadzone,
        OuterRingSprint = OuterRingSprint,
        MenuCursorSpeed = MenuCursorSpeed,
        ShowUtilityBar = ShowUtilityBar,
        CustomBindings = new Dictionary<string, string>(CustomBindings ?? [], StringComparer.OrdinalIgnoreCase),
    };

    static double ClampFinite(double value, double min, double max, double fallback) =>
        double.IsFinite(value) ? Math.Clamp(value, min, max) : fallback;
}
