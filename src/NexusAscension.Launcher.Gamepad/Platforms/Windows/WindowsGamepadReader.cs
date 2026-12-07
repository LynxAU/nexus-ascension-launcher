using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace NexusAscension.Launcher.Gamepad.Platforms.Windows;

/// <summary>
/// Windows gamepad reader: polls XInput first (Xbox controllers) and falls back to WinMM HID
/// (<c>joyGetDevCapsW</c> / <c>joyGetPosEx</c>) for DualShock 4, DualSense, Switch Pro, and generic gamepads.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WindowsGamepadReader : IGamepadReader
{
    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate uint XInputGetStateFn(uint dwUserIndex, out XInputState pState);

    readonly IntPtr _xinputLib;
    readonly XInputGetStateFn? _xinputGetState;
    int _activeXInputSlot = -1;
    uint _activeWinMmId = uint.MaxValue;
    ControllerInfo? _activeInfo;

    public ControllerInfo? ActiveController => _activeInfo;

    public WindowsGamepadReader()
    {
        foreach (string dll in new[] { "xinput1_4.dll", "xinput1_3.dll", "xinput9_1_0.dll" })
        {
            if (NativeLibrary.TryLoad(dll, out IntPtr lib))
            {
                if (NativeLibrary.TryGetExport(lib, "XInputGetState", out IntPtr export))
                {
                    _xinputLib = lib;
                    _xinputGetState = Marshal.GetDelegateForFunctionPointer<XInputGetStateFn>(export);
                    break;
                }
                NativeLibrary.Free(lib);
            }
        }
    }

    public GamepadState Poll()
    {
        if (PollXInput() is { Connected: true } xinputState)
            return xinputState;

        if (PollWinMm() is { Connected: true } winmmState)
            return winmmState;

        _activeXInputSlot = -1;
        _activeWinMmId = uint.MaxValue;
        _activeInfo = null;
        return default;
    }

    GamepadState PollXInput()
    {
        if (_xinputGetState is null)
            return default;

        for (uint slot = 0; slot < 4; slot++)
        {
            if (_xinputGetState(slot, out XInputState state) != 0)
                continue;

            _activeWinMmId = uint.MaxValue;
            if (_activeXInputSlot != (int)slot || _activeInfo is null)
            {
                _activeXInputSlot = (int)slot;
                _activeInfo = ControllerDetector.Detect(
                    ControllerDetector.VendorMicrosoft, 0, $"Xbox Controller (Slot {slot + 1})", "XInput");
            }

            GamepadButtons buttons = MapXInputButtons(state.Buttons);
            return new GamepadState(
                Connected: true,
                Buttons: buttons,
                LeftX: NormSigned(state.ThumbLX),
                LeftY: NormSigned(state.ThumbLY),
                RightX: NormSigned(state.ThumbRX),
                RightY: NormSigned(state.ThumbRY),
                LeftTrigger: state.LeftTrigger / 255f,
                RightTrigger: state.RightTrigger / 255f);
        }

        return default;
    }

    GamepadState PollWinMm()
    {
        try
        {
            uint count = Math.Min(joyGetNumDevs(), 16u);
            for (uint id = 0; id < count; id++)
            {
                var caps = new JOYCAPSW();
                if (joyGetDevCapsW((UIntPtr)id, ref caps, (uint)Marshal.SizeOf<JOYCAPSW>()) != 0)
                    continue;

                var pos = new JOYINFOEX
                {
                    dwSize = (uint)Marshal.SizeOf<JOYINFOEX>(),
                    dwFlags = 0x000000FF, // JOY_RETURNALL
                };
                if (joyGetPosEx(id, ref pos) != 0)
                    continue;

                _activeXInputSlot = -1;
                if (_activeWinMmId != id || _activeInfo is null
                    || _activeInfo.VendorId != caps.wMid || _activeInfo.ProductId != caps.wPid)
                {
                    _activeWinMmId = id;
                    _activeInfo = ControllerDetector.Detect(caps.wMid, caps.wPid, caps.GetName(), "WinMM HID");
                }

                return MapWinMmState(_activeInfo, in caps, in pos);
            }
        }
        catch
        {
            // Missing or locked multimedia driver should never crash the launcher.
        }

        return default;
    }

    static GamepadState MapWinMmState(ControllerInfo info, in JOYCAPSW caps, in JOYINFOEX pos)
    {
        GamepadButtons buttons = MapPov(pos.dwPOV);
        uint b = pos.dwButtons;
        float lt = 0f;
        float rt = 0f;

        float lx = NormAxis(pos.dwXpos, caps.wXmin, caps.wXmax);
        float ly = -NormAxis(pos.dwYpos, caps.wYmin, caps.wYmax);
        float rx = NormAxis(pos.dwZpos, caps.wZmin, caps.wZmax);
        float ry = -NormAxis(pos.dwRpos, caps.wRmin, caps.wRmax);

        if (info.VendorId == ControllerDetector.VendorSony)
        {
            if ((b & (1u << 0)) != 0) buttons |= GamepadButtons.X;
            if ((b & (1u << 1)) != 0) buttons |= GamepadButtons.A;
            if ((b & (1u << 2)) != 0) buttons |= GamepadButtons.B;
            if ((b & (1u << 3)) != 0) buttons |= GamepadButtons.Y;
            if ((b & (1u << 4)) != 0) buttons |= GamepadButtons.LeftShoulder;
            if ((b & (1u << 5)) != 0) buttons |= GamepadButtons.RightShoulder;
            if ((b & (1u << 8)) != 0) buttons |= GamepadButtons.View;
            if ((b & (1u << 9)) != 0) buttons |= GamepadButtons.Menu;
            if ((b & (1u << 10)) != 0) buttons |= GamepadButtons.LeftStick;
            if ((b & (1u << 11)) != 0) buttons |= GamepadButtons.RightStick;
            if ((b & (1u << 12)) != 0) buttons |= GamepadButtons.Guide;
            if ((b & (1u << 13)) != 0) buttons |= GamepadButtons.Touchpad;

            lt = (caps.wCaps & 0x0008u) != 0 ? NormTrigger(pos.dwUpos, caps.wUmin, caps.wUmax) : ((b & (1u << 6)) != 0 ? 1f : 0f);
            rt = (caps.wCaps & 0x0010u) != 0 ? NormTrigger(pos.dwVpos, caps.wVmin, caps.wVmax) : ((b & (1u << 7)) != 0 ? 1f : 0f);
            if ((b & (1u << 6)) != 0 && lt < 0.5f) lt = 1f;
            if ((b & (1u << 7)) != 0 && rt < 0.5f) rt = 1f;
        }
        else if (info.VendorId == ControllerDetector.VendorNintendo)
        {
            if ((b & (1u << 0)) != 0) buttons |= GamepadButtons.A; // South physical button
            if ((b & (1u << 1)) != 0) buttons |= GamepadButtons.B; // East physical button
            if ((b & (1u << 2)) != 0) buttons |= GamepadButtons.X; // West physical button
            if ((b & (1u << 3)) != 0) buttons |= GamepadButtons.Y; // North physical button
            if ((b & (1u << 4)) != 0) buttons |= GamepadButtons.LeftShoulder;
            if ((b & (1u << 5)) != 0) buttons |= GamepadButtons.RightShoulder;
            if ((b & (1u << 6)) != 0) lt = 1f;
            if ((b & (1u << 7)) != 0) rt = 1f;
            if ((b & (1u << 8)) != 0) buttons |= GamepadButtons.View;
            if ((b & (1u << 9)) != 0) buttons |= GamepadButtons.Menu;
            if ((b & (1u << 10)) != 0) buttons |= GamepadButtons.LeftStick;
            if ((b & (1u << 11)) != 0) buttons |= GamepadButtons.RightStick;
            if ((b & (1u << 12)) != 0) buttons |= GamepadButtons.Guide;
        }
        else
        {
            if ((b & (1u << 0)) != 0) buttons |= GamepadButtons.A;
            if ((b & (1u << 1)) != 0) buttons |= GamepadButtons.B;
            if ((b & (1u << 2)) != 0) buttons |= GamepadButtons.X;
            if ((b & (1u << 3)) != 0) buttons |= GamepadButtons.Y;
            if ((b & (1u << 4)) != 0) buttons |= GamepadButtons.LeftShoulder;
            if ((b & (1u << 5)) != 0) buttons |= GamepadButtons.RightShoulder;
            if ((b & (1u << 6)) != 0) buttons |= GamepadButtons.View;
            if ((b & (1u << 7)) != 0) buttons |= GamepadButtons.Menu;
            if ((b & (1u << 8)) != 0) buttons |= GamepadButtons.LeftStick;
            if ((b & (1u << 9)) != 0) buttons |= GamepadButtons.RightStick;

            rx = NormAxis(pos.dwRpos, caps.wRmin, caps.wRmax);
            ry = -NormAxis(pos.dwUpos, caps.wUmin, caps.wUmax);
            float z = NormAxis(pos.dwZpos, caps.wZmin, caps.wZmax);
            if (z > 0.05f) lt = Math.Clamp(z, 0f, 1f);
            else if (z < -0.05f) rt = Math.Clamp(-z, 0f, 1f);
        }

        return new GamepadState(true, buttons, lx, ly, rx, ry, lt, rt);
    }

    static GamepadButtons MapPov(uint pov)
    {
        if (pov >= 36000)
            return GamepadButtons.None;

        GamepadButtons dpad = GamepadButtons.None;
        if (pov >= 31500 || pov <= 4500) dpad |= GamepadButtons.DPadUp;
        if (pov is >= 4500 and <= 13500) dpad |= GamepadButtons.DPadRight;
        if (pov is >= 13500 and <= 22500) dpad |= GamepadButtons.DPadDown;
        if (pov is >= 22500 and <= 31500) dpad |= GamepadButtons.DPadLeft;
        return dpad;
    }

    static GamepadButtons MapXInputButtons(ushort w)
    {
        GamepadButtons b = GamepadButtons.None;
        if ((w & 0x0001) != 0) b |= GamepadButtons.DPadUp;
        if ((w & 0x0002) != 0) b |= GamepadButtons.DPadDown;
        if ((w & 0x0004) != 0) b |= GamepadButtons.DPadLeft;
        if ((w & 0x0008) != 0) b |= GamepadButtons.DPadRight;
        if ((w & 0x0010) != 0) b |= GamepadButtons.Menu;
        if ((w & 0x0020) != 0) b |= GamepadButtons.View;
        if ((w & 0x0040) != 0) b |= GamepadButtons.LeftStick;
        if ((w & 0x0080) != 0) b |= GamepadButtons.RightStick;
        if ((w & 0x0100) != 0) b |= GamepadButtons.LeftShoulder;
        if ((w & 0x0200) != 0) b |= GamepadButtons.RightShoulder;
        if ((w & 0x1000) != 0) b |= GamepadButtons.A;
        if ((w & 0x2000) != 0) b |= GamepadButtons.B;
        if ((w & 0x4000) != 0) b |= GamepadButtons.X;
        if ((w & 0x8000) != 0) b |= GamepadButtons.Y;
        return b;
    }

    static float NormSigned(short value) =>
        value == short.MinValue ? -1f : Math.Clamp(value / 32767f, -1f, 1f);

    static float NormAxis(uint value, uint min, uint max)
    {
        if (max <= min)
            return 0f;
        double span = max - min;
        return Math.Clamp((float)(((value - min) / span) * 2.0 - 1.0), -1f, 1f);
    }

    static float NormTrigger(uint value, uint min, uint max)
    {
        if (max <= min)
            return 0f;
        return Math.Clamp((float)((value - min) / (double)(max - min)), 0f, 1f);
    }

    public void Dispose()
    {
        if (_xinputLib != IntPtr.Zero)
            NativeLibrary.Free(_xinputLib);
    }

    [DllImport("winmm.dll")]
    static extern uint joyGetNumDevs();

    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    static extern uint joyGetDevCapsW(UIntPtr uJoyID, ref JOYCAPSW pjc, uint cbjc);

    [DllImport("winmm.dll")]
    static extern uint joyGetPosEx(uint uJoyID, ref JOYINFOEX pji);

    [StructLayout(LayoutKind.Sequential)]
    struct XInputState
    {
        public uint PacketNumber;
        public ushort Buttons;
        public byte LeftTrigger;
        public byte RightTrigger;
        public short ThumbLX;
        public short ThumbLY;
        public short ThumbRX;
        public short ThumbRY;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    unsafe struct JOYCAPSW
    {
        public ushort wMid;
        public ushort wPid;
        public fixed char szPname[32];
        public uint wXmin, wXmax;
        public uint wYmin, wYmax;
        public uint wZmin, wZmax;
        public uint wNumButtons;
        public uint wPeriodMin, wPeriodMax;
        public uint wRmin, wRmax;
        public uint wUmin, wUmax;
        public uint wVmin, wVmax;
        public uint wCaps;
        public uint wMaxAxes, wNumAxes, wMaxButtons;
        public fixed char szRegKey[32];
        public fixed char szOEMVxD[260];

        public string GetName()
        {
            fixed (char* ptr = szPname)
            {
                return new string(ptr).TrimEnd('\0');
            }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct JOYINFOEX
    {
        public uint dwSize;
        public uint dwFlags;
        public uint dwXpos;
        public uint dwYpos;
        public uint dwZpos;
        public uint dwRpos;
        public uint dwUpos;
        public uint dwVpos;
        public uint dwButtons;
        public uint dwButtonNumber;
        public uint dwPOV;
        public uint dwReserved1;
        public uint dwReserved2;
    }
}
