namespace NexusAscension.Launcher.Gamepad;

[Flags]
public enum GamepadButtons
{
    None = 0,
    A = 1 << 0,
    B = 1 << 1,
    X = 1 << 2,
    Y = 1 << 3,
    LeftShoulder = 1 << 4,
    RightShoulder = 1 << 5,
    LeftStick = 1 << 6,
    RightStick = 1 << 7,
    View = 1 << 8,
    Menu = 1 << 9,
    DPadUp = 1 << 10,
    DPadDown = 1 << 11,
    DPadLeft = 1 << 12,
    DPadRight = 1 << 13,
    Guide = 1 << 14,
    Touchpad = 1 << 15,
}

/// <summary>Normalized snapshot of the active controller (+1 stick Y = up).</summary>
public readonly record struct GamepadState(
    bool Connected,
    GamepadButtons Buttons,
    float LeftX,
    float LeftY,
    float RightX,
    float RightY,
    float LeftTrigger,
    float RightTrigger)
{
    public bool Has(GamepadButtons button) => (Buttons & button) == button;
}

public sealed record ControllerInfo(
    string Name,
    ushort VendorId,
    ushort ProductId,
    string DetectedGlyphs,
    string Backend);

public readonly record struct GameFocusState(
    bool IsGameForeground,
    bool IsCursorVisible);
