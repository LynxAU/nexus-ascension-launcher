using System.Buffers.Binary;

namespace NexusAscension.Launcher.Gamepad.Platforms.Linux;

/// <summary>
/// Stateful parser for Linux <c>/dev/input/js*</c> 8-byte <c>struct js_event</c> packets
/// (<c>u32 time, s16 value, u8 type, u8 number</c>). Platform-independent for cross-OS testing.
/// </summary>
public sealed class LinuxJsEventParser(ControllerInfo info)
{
    const byte JsEventButton = 0x01;
    const byte JsEventAxis = 0x02;
    const byte JsEventInit = 0x80;

    readonly bool[] _buttons = new bool[32];
    readonly float[] _axes = new float[16];
    readonly bool[] _axisSeen = new bool[16];

    public bool HasEvents { get; private set; }

    public void Feed(ReadOnlySpan<byte> packet8Bytes)
    {
        if (packet8Bytes.Length < 8)
            return;

        short value = BinaryPrimitives.ReadInt16LittleEndian(packet8Bytes.Slice(4, 2));
        byte type = (byte)(packet8Bytes[6] & ~JsEventInit);
        byte number = packet8Bytes[7];

        if (type == JsEventButton && number < _buttons.Length)
        {
            _buttons[number] = value != 0;
            HasEvents = true;
        }
        else if (type == JsEventAxis && number < _axes.Length)
        {
            _axes[number] = value == short.MinValue ? -1f : Math.Clamp(value / 32767f, -1f, 1f);
            _axisSeen[number] = true;
            HasEvents = true;
        }
    }

    public GamepadState Snapshot(bool connected = true)
    {
        if (!connected)
            return default;

        GamepadButtons btns = GamepadButtons.None;
        float lt = _axisSeen[2] ? Math.Clamp((_axes[2] + 1f) * 0.5f, 0f, 1f) : 0f;
        float rt = _axisSeen[5] ? Math.Clamp((_axes[5] + 1f) * 0.5f, 0f, 1f) : 0f;

        if (info.VendorId == ControllerDetector.VendorSony)
        {
            if (_buttons[0]) btns |= GamepadButtons.A;
            if (_buttons[1]) btns |= GamepadButtons.B;
            if (_buttons[2]) btns |= GamepadButtons.Y;
            if (_buttons[3]) btns |= GamepadButtons.X;
            if (_buttons[4]) btns |= GamepadButtons.LeftShoulder;
            if (_buttons[5]) btns |= GamepadButtons.RightShoulder;
            if (_buttons[6] && lt < 0.5f) lt = 1f;
            if (_buttons[7] && rt < 0.5f) rt = 1f;
            if (_buttons[8]) btns |= GamepadButtons.View;
            if (_buttons[9]) btns |= GamepadButtons.Menu;
            if (_buttons[10]) btns |= GamepadButtons.Guide;
            if (_buttons[11]) btns |= GamepadButtons.LeftStick;
            if (_buttons[12]) btns |= GamepadButtons.RightStick;
        }
        else
        {
            if (_buttons[0]) btns |= GamepadButtons.A;
            if (_buttons[1]) btns |= GamepadButtons.B;
            if (_buttons[2]) btns |= GamepadButtons.X;
            if (_buttons[3]) btns |= GamepadButtons.Y;
            if (_buttons[4]) btns |= GamepadButtons.LeftShoulder;
            if (_buttons[5]) btns |= GamepadButtons.RightShoulder;
            if (_buttons[6]) btns |= GamepadButtons.View;
            if (_buttons[7]) btns |= GamepadButtons.Menu;
            if (_buttons[8]) btns |= GamepadButtons.Guide;
            if (_buttons[9]) btns |= GamepadButtons.LeftStick;
            if (_buttons[10]) btns |= GamepadButtons.RightStick;
        }

        if (_axes[6] <= -0.5f) btns |= GamepadButtons.DPadLeft;
        else if (_axes[6] >= 0.5f) btns |= GamepadButtons.DPadRight;
        if (_axes[7] <= -0.5f) btns |= GamepadButtons.DPadUp;
        else if (_axes[7] >= 0.5f) btns |= GamepadButtons.DPadDown;

        return new GamepadState(
            Connected: true,
            Buttons: btns,
            LeftX: _axes[0],
            LeftY: -_axes[1],
            RightX: _axes[3],
            RightY: -_axes[4],
            LeftTrigger: lt,
            RightTrigger: rt);
    }
}
