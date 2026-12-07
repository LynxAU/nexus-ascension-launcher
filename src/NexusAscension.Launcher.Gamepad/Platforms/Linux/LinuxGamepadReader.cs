using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace NexusAscension.Launcher.Gamepad.Platforms.Linux;

/// <summary>
/// Linux gamepad reader: prefers <c>libSDL2-2.0.so.0</c> GameController API (handling Xbox, DualSense,
/// DualShock 4, Switch Pro, Steam Deck cleanly), and falls back to <c>/dev/input/js*</c> via non-blocking poll.
/// </summary>
[SupportedOSPlatform("linux")]
public sealed class LinuxGamepadReader : IGamepadReader
{
    const uint SdlInitGameController = 0x00002000;

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int SdlInitSubSystemFn(uint flags);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate void SdlGameControllerUpdateFn();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int SdlNumJoysticksFn();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int SdlIsGameControllerFn(int joystickIndex);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate IntPtr SdlGameControllerOpenFn(int joystickIndex);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate void SdlGameControllerCloseFn(IntPtr controller);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int SdlGameControllerGetAttachedFn(IntPtr controller);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate IntPtr SdlGameControllerNameFn(IntPtr controller);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate ushort SdlGameControllerGetVendorFn(IntPtr controller);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate ushort SdlGameControllerGetProductFn(IntPtr controller);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate byte SdlGameControllerGetButtonFn(IntPtr controller, int button);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate short SdlGameControllerGetAxisFn(IntPtr controller, int axis);

    readonly IntPtr _sdlLib;
    readonly SdlGameControllerUpdateFn? _sdlUpdate;
    readonly SdlNumJoysticksFn? _sdlNumJoysticks;
    readonly SdlIsGameControllerFn? _sdlIsGameController;
    readonly SdlGameControllerOpenFn? _sdlOpen;
    readonly SdlGameControllerCloseFn? _sdlClose;
    readonly SdlGameControllerGetAttachedFn? _sdlGetAttached;
    readonly SdlGameControllerNameFn? _sdlName;
    readonly SdlGameControllerGetVendorFn? _sdlVendor;
    readonly SdlGameControllerGetProductFn? _sdlProduct;
    readonly SdlGameControllerGetButtonFn? _sdlGetButton;
    readonly SdlGameControllerGetAxisFn? _sdlGetAxis;

    IntPtr _sdlController;
    ControllerInfo? _activeInfo;

    int _jsFd = -1;
    string? _jsPath;
    LinuxJsEventParser? _jsParser;

    public ControllerInfo? ActiveController => _activeInfo;

    public LinuxGamepadReader()
    {
        if (!TryLoadSdl(out IntPtr lib))
            return;

        if (TryExport<SdlInitSubSystemFn>(lib, "SDL_InitSubSystem", out var initSub)
            && initSub is not null
            && TryExport<SdlGameControllerUpdateFn>(lib, "SDL_GameControllerUpdate", out _sdlUpdate)
            && TryExport<SdlNumJoysticksFn>(lib, "SDL_NumJoysticks", out _sdlNumJoysticks)
            && TryExport<SdlIsGameControllerFn>(lib, "SDL_IsGameController", out _sdlIsGameController)
            && TryExport<SdlGameControllerOpenFn>(lib, "SDL_GameControllerOpen", out _sdlOpen)
            && TryExport<SdlGameControllerCloseFn>(lib, "SDL_GameControllerClose", out _sdlClose)
            && TryExport<SdlGameControllerGetAttachedFn>(lib, "SDL_GameControllerGetAttached", out _sdlGetAttached)
            && TryExport<SdlGameControllerNameFn>(lib, "SDL_GameControllerName", out _sdlName)
            && TryExport<SdlGameControllerGetVendorFn>(lib, "SDL_GameControllerGetVendor", out _sdlVendor)
            && TryExport<SdlGameControllerGetProductFn>(lib, "SDL_GameControllerGetProduct", out _sdlProduct)
            && TryExport<SdlGameControllerGetButtonFn>(lib, "SDL_GameControllerGetButton", out _sdlGetButton)
            && TryExport<SdlGameControllerGetAxisFn>(lib, "SDL_GameControllerGetAxis", out _sdlGetAxis))
        {
            if (initSub(SdlInitGameController) == 0)
            {
                _sdlLib = lib;
                return;
            }
        }

        NativeLibrary.Free(lib);
    }

    public GamepadState Poll()
    {
        if (_sdlLib != IntPtr.Zero)
        {
            if (PollSdl() is { Connected: true } sdlState)
                return sdlState;
        }

        if (PollJsDev() is { Connected: true } jsState)
            return jsState;

        _activeInfo = null;
        return default;
    }

    GamepadState PollSdl()
    {
        try
        {
            _sdlUpdate!();

            if (_sdlController != IntPtr.Zero && _sdlGetAttached!(_sdlController) == 0)
            {
                _sdlClose!(_sdlController);
                _sdlController = IntPtr.Zero;
                _activeInfo = null;
            }

            if (_sdlController == IntPtr.Zero)
            {
                int count = _sdlNumJoysticks!();
                for (int i = 0; i < count; i++)
                {
                    if (_sdlIsGameController!(i) == 0)
                        continue;

                    IntPtr handle = _sdlOpen!(i);
                    if (handle == IntPtr.Zero)
                        continue;

                    _sdlController = handle;
                    ushort vid = _sdlVendor!(handle);
                    ushort pid = _sdlProduct!(handle);
                    string? rawName = Marshal.PtrToStringUTF8(_sdlName!(handle));
                    _activeInfo = ControllerDetector.Detect(vid, pid, rawName, "SDL2");
                    CloseJsDev();
                    break;
                }
            }

            if (_sdlController == IntPtr.Zero)
                return default;

            GamepadButtons buttons = GamepadButtons.None;
            if (_sdlGetButton!(_sdlController, 0) != 0) buttons |= GamepadButtons.A;
            if (_sdlGetButton(_sdlController, 1) != 0) buttons |= GamepadButtons.B;
            if (_sdlGetButton(_sdlController, 2) != 0) buttons |= GamepadButtons.X;
            if (_sdlGetButton(_sdlController, 3) != 0) buttons |= GamepadButtons.Y;
            if (_sdlGetButton(_sdlController, 4) != 0) buttons |= GamepadButtons.View;
            if (_sdlGetButton(_sdlController, 5) != 0) buttons |= GamepadButtons.Guide;
            if (_sdlGetButton(_sdlController, 6) != 0) buttons |= GamepadButtons.Menu;
            if (_sdlGetButton(_sdlController, 7) != 0) buttons |= GamepadButtons.LeftStick;
            if (_sdlGetButton(_sdlController, 8) != 0) buttons |= GamepadButtons.RightStick;
            if (_sdlGetButton(_sdlController, 9) != 0) buttons |= GamepadButtons.LeftShoulder;
            if (_sdlGetButton(_sdlController, 10) != 0) buttons |= GamepadButtons.RightShoulder;
            if (_sdlGetButton(_sdlController, 11) != 0) buttons |= GamepadButtons.DPadUp;
            if (_sdlGetButton(_sdlController, 12) != 0) buttons |= GamepadButtons.DPadDown;
            if (_sdlGetButton(_sdlController, 13) != 0) buttons |= GamepadButtons.DPadLeft;
            if (_sdlGetButton(_sdlController, 14) != 0) buttons |= GamepadButtons.DPadRight;
            if (_sdlGetButton(_sdlController, 20) != 0) buttons |= GamepadButtons.Touchpad;

            return new GamepadState(
                Connected: true,
                Buttons: buttons,
                LeftX: NormSigned(_sdlGetAxis!(_sdlController, 0)),
                LeftY: -NormSigned(_sdlGetAxis(_sdlController, 1)),
                RightX: NormSigned(_sdlGetAxis(_sdlController, 2)),
                RightY: -NormSigned(_sdlGetAxis(_sdlController, 3)),
                LeftTrigger: Math.Clamp(_sdlGetAxis(_sdlController, 4) / 32767f, 0f, 1f),
                RightTrigger: Math.Clamp(_sdlGetAxis(_sdlController, 5) / 32767f, 0f, 1f));
        }
        catch
        {
            return default;
        }
    }

    GamepadState PollJsDev()
    {
        try
        {
            if (_jsFd >= 0 && (_jsPath is null || !File.Exists(_jsPath)))
                CloseJsDev();

            if (_jsFd < 0)
            {
                for (int idx = 0; idx < 4; idx++)
                {
                    string devPath = $"/dev/input/js{idx}";
                    if (!File.Exists(devPath))
                        continue;

                    int fd = LibcOpen(devPath, 0); // O_RDONLY; paired with poll(timeout=0) before read
                    if (fd < 0)
                        continue;

                    var info = ReadSysfsJsInfo(idx);
                    _jsFd = fd;
                    _jsPath = devPath;
                    _jsParser = new LinuxJsEventParser(info);
                    _activeInfo = info;
                    break;
                }
            }

            if (_jsFd < 0 || _jsParser is null)
                return default;

            Span<byte> packet = stackalloc byte[8];
            for (int n = 0; n < 64; n++)
            {
                var pfd = new PollFd { fd = _jsFd, events = 1 /* POLLIN */, revents = 0 };
                int ready = LibcPoll(ref pfd, 1, 0);
                if (ready < 0 || (pfd.revents & (0x08 | 0x10 | 0x20)) != 0)
                {
                    CloseJsDev();
                    return default;
                }
                if (ready == 0 || (pfd.revents & 1) == 0)
                    break;

                nint bytesRead = ReadPacket(_jsFd, packet);
                if (bytesRead == 8)
                {
                    _jsParser.Feed(packet);
                }
                else if (bytesRead <= 0)
                {
                    CloseJsDev();
                    return default;
                }
            }

            return _jsParser.Snapshot(connected: true);
        }
        catch
        {
            CloseJsDev();
            return default;
        }
    }

    static unsafe nint ReadPacket(int fd, Span<byte> buf)
    {
        fixed (byte* p = buf)
        {
            return LibcRead(fd, p, (nuint)buf.Length);
        }
    }

    static ControllerInfo ReadSysfsJsInfo(int idx)
    {
        string sysDir = $"/sys/class/input/js{idx}/device";
        string? name = TryReadSysFile(Path.Combine(sysDir, "name"));
        ushort vid = TryReadHex16(Path.Combine(sysDir, "id", "vendor"));
        ushort pid = TryReadHex16(Path.Combine(sysDir, "id", "product"));
        return ControllerDetector.Detect(vid, pid, name, "Linux js");
    }

    static string? TryReadSysFile(string path)
    {
        try { return File.Exists(path) ? File.ReadAllText(path).Trim() : null; }
        catch { return null; }
    }

    static ushort TryReadHex16(string path)
    {
        string? text = TryReadSysFile(path);
        return ushort.TryParse(text, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out ushort v) ? v : (ushort)0;
    }

    void CloseJsDev()
    {
        if (_jsFd >= 0)
        {
            _ = LibcClose(_jsFd);
            _jsFd = -1;
        }
        _jsPath = null;
        _jsParser = null;
    }

    static bool TryLoadSdl(out IntPtr lib)
    {
        foreach (string name in new[] { "libSDL2-2.0.so.0", "libSDL2.so" })
        {
            if (NativeLibrary.TryLoad(name, out lib))
                return true;
        }
        lib = IntPtr.Zero;
        return false;
    }

    static bool TryExport<T>(IntPtr lib, string name, out T? fn) where T : Delegate
    {
        if (NativeLibrary.TryGetExport(lib, name, out IntPtr addr))
        {
            fn = Marshal.GetDelegateForFunctionPointer<T>(addr);
            return true;
        }
        fn = null;
        return false;
    }

    static float NormSigned(short value) =>
        value == short.MinValue ? -1f : Math.Clamp(value / 32767f, -1f, 1f);

    public void Dispose()
    {
        CloseJsDev();
        if (_sdlController != IntPtr.Zero && _sdlClose is not null)
        {
            _sdlClose(_sdlController);
            _sdlController = IntPtr.Zero;
        }
        if (_sdlLib != IntPtr.Zero)
            NativeLibrary.Free(_sdlLib);
    }

    [DllImport("libc", EntryPoint = "open", CharSet = CharSet.Ansi)]
    static extern int LibcOpen(string pathname, int flags);

    [DllImport("libc", EntryPoint = "poll")]
    static extern int LibcPoll(ref PollFd fds, nuint nfds, int timeout);

    [DllImport("libc", EntryPoint = "read")]
    static extern unsafe nint LibcRead(int fd, byte* buf, nuint count);

    [DllImport("libc", EntryPoint = "close")]
    static extern int LibcClose(int fd);

    [StructLayout(LayoutKind.Sequential)]
    struct PollFd
    {
        public int fd;
        public short events;
        public short revents;
    }
}
