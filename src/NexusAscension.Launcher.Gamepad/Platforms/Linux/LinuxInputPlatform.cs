using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace NexusAscension.Launcher.Gamepad.Platforms.Linux;

/// <summary>
/// Linux X11/XTest/XFixes focus/cursor detector and input injector supporting Wine/Proton WildStar clients.
/// Degrades cleanly to no-op when X11 libraries or DISPLAY are unavailable.
/// </summary>
[SupportedOSPlatform("linux")]
public sealed class LinuxInputPlatform : IGameWindowMonitor, IInputSink
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate IntPtr XOpenDisplayFn(IntPtr displayName);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XCloseDisplayFn(IntPtr display);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XFlushFn(IntPtr display);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XFreeFn(IntPtr data);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate IntPtr XDefaultRootWindowFn(IntPtr display);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate IntPtr XInternAtomFn(IntPtr display, [MarshalAs(UnmanagedType.LPUTF8Str)] string atomName, int onlyIfExists);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XGetWindowPropertyFn(
        IntPtr display, IntPtr w, IntPtr property, nint longOffset, nint longLength, int delete,
        IntPtr reqType, out IntPtr actualTypeReturn, out int actualFormatReturn,
        out nuint nitemsReturn, out nuint bytesAfterReturn, out IntPtr propReturn);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XGetInputFocusFn(IntPtr display, out IntPtr focusReturn, out int revertToReturn);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XFetchNameFn(IntPtr display, IntPtr w, out IntPtr windowNameReturn);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate uint XKeysymToKeycodeFn(IntPtr display, nuint keysym);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XTestFakeKeyEventFn(IntPtr display, uint keycode, int isPress, nuint delay);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XTestFakeButtonEventFn(IntPtr display, uint button, int isPress, nuint delay);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int XTestFakeRelativeMotionEventFn(IntPtr display, int x, int y, nuint delay);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate IntPtr XFixesGetCursorImageFn(IntPtr display);

    readonly IntPtr _x11Lib;
    readonly IntPtr _xtstLib;
    readonly IntPtr _xfixesLib;
    readonly IntPtr _display;
    readonly IntPtr _root;
    readonly IntPtr _netActiveWindowAtom;
    readonly IntPtr _wmClassAtom;

    readonly XCloseDisplayFn? _closeDisplay;
    readonly XFlushFn? _flush;
    readonly XFreeFn? _xfree;
    readonly XGetWindowPropertyFn? _getWindowProperty;
    readonly XGetInputFocusFn? _getInputFocus;
    readonly XFetchNameFn? _fetchName;
    readonly XKeysymToKeycodeFn? _keysymToKeycode;
    readonly XTestFakeKeyEventFn? _fakeKey;
    readonly XTestFakeButtonEventFn? _fakeButton;
    readonly XTestFakeRelativeMotionEventFn? _fakeRelMotion;
    readonly XFixesGetCursorImageFn? _getCursorImage;

    readonly Dictionary<VirtualKey, uint> _keycodeCache = new();
    readonly HashSet<VirtualKey> _heldKeys = [];
    readonly HashSet<MouseButton> _heldMouse = [];

    IntPtr _lastFocusWindow;
    bool _lastFocusWasWildStar;

    public LinuxInputPlatform()
    {
        if (string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("DISPLAY")))
            return;
        if (!TryLoadAny(out _x11Lib, "libX11.so.6", "libX11.so"))
            return;
        if (!TryLoadAny(out _xtstLib, "libXtst.so.6", "libXtst.so"))
            return;
        _ = TryLoadAny(out _xfixesLib, "libXfixes.so.3", "libXfixes.so");

        if (!TryExport<XOpenDisplayFn>(_x11Lib, "XOpenDisplay", out XOpenDisplayFn? openDisplay)
            || !TryExport<XCloseDisplayFn>(_x11Lib, "XCloseDisplay", out _closeDisplay)
            || !TryExport<XFlushFn>(_x11Lib, "XFlush", out _flush)
            || !TryExport<XFreeFn>(_x11Lib, "XFree", out _xfree)
            || !TryExport<XDefaultRootWindowFn>(_x11Lib, "XDefaultRootWindow", out XDefaultRootWindowFn? defaultRoot)
            || !TryExport<XInternAtomFn>(_x11Lib, "XInternAtom", out XInternAtomFn? internAtom)
            || !TryExport<XGetWindowPropertyFn>(_x11Lib, "XGetWindowProperty", out _getWindowProperty)
            || !TryExport<XGetInputFocusFn>(_x11Lib, "XGetInputFocus", out _getInputFocus)
            || !TryExport<XFetchNameFn>(_x11Lib, "XFetchName", out _fetchName)
            || !TryExport<XKeysymToKeycodeFn>(_x11Lib, "XKeysymToKeycode", out _keysymToKeycode)
            || !TryExport<XTestFakeKeyEventFn>(_xtstLib, "XTestFakeKeyEvent", out _fakeKey)
            || !TryExport<XTestFakeButtonEventFn>(_xtstLib, "XTestFakeButtonEvent", out _fakeButton)
            || !TryExport<XTestFakeRelativeMotionEventFn>(_xtstLib, "XTestFakeRelativeMotionEvent", out _fakeRelMotion)
            || openDisplay is null || defaultRoot is null || internAtom is null)
        {
            CleanupLibs();
            return;
        }

        if (_xfixesLib != IntPtr.Zero)
            _ = TryExport<XFixesGetCursorImageFn>(_xfixesLib, "XFixesGetCursorImage", out _getCursorImage);

        _display = openDisplay(IntPtr.Zero);
        if (_display == IntPtr.Zero)
        {
            CleanupLibs();
            return;
        }

        _root = defaultRoot(_display);
        _netActiveWindowAtom = internAtom(_display, "_NET_ACTIVE_WINDOW", 0);
        _wmClassAtom = internAtom(_display, "WM_CLASS", 1);
    }

    public GameFocusState Query(int? gameProcessId)
    {
        if (_display == IntPtr.Zero)
            return new GameFocusState(false, false);

        try
        {
            IntPtr activeWin = GetActiveWindow();
            if (activeWin == IntPtr.Zero)
                return new GameFocusState(false, false);

            if (activeWin != _lastFocusWindow)
            {
                _lastFocusWindow = activeWin;
                _lastFocusWasWildStar = IsWildStarWindow(activeWin);
            }

            if (!_lastFocusWasWildStar)
                return new GameFocusState(false, false);

            bool cursorVisible = QueryCursorVisible();
            return new GameFocusState(true, cursorVisible);
        }
        catch
        {
            return new GameFocusState(false, false);
        }
    }

    IntPtr GetActiveWindow()
    {
        if (_netActiveWindowAtom != IntPtr.Zero
            && _getWindowProperty!(_display, _root, _netActiveWindowAtom, 0, 1, 0, IntPtr.Zero,
                out _, out int format, out nuint count, out _, out IntPtr prop) == 0)
        {
            try
            {
                if (prop != IntPtr.Zero && count > 0 && format == 32)
                {
                    nint val = Marshal.ReadIntPtr(prop);
                    if (val != 0)
                        return val;
                }
            }
            finally
            {
                if (prop != IntPtr.Zero)
                    _xfree!(prop);
            }
        }

        _ = _getInputFocus!(_display, out IntPtr focus, out _);
        return focus;
    }

    bool IsWildStarWindow(IntPtr window)
    {
        if (_fetchName!(_display, window, out IntPtr namePtr) != 0 && namePtr != IntPtr.Zero)
        {
            try
            {
                string title = Marshal.PtrToStringUTF8(namePtr) ?? "";
                if (MatchesWildStarClient(title))
                    return true;
            }
            finally
            {
                _xfree!(namePtr);
            }
        }

        if (_wmClassAtom != IntPtr.Zero
            && _getWindowProperty!(_display, window, _wmClassAtom, 0, 64, 0, IntPtr.Zero,
                out _, out int format, out nuint count, out _, out IntPtr prop) == 0)
        {
            try
            {
                if (prop != IntPtr.Zero && format == 8 && count > 0)
                {
                    byte[] raw = new byte[(int)count];
                    Marshal.Copy(prop, raw, 0, raw.Length);
                    string cls = System.Text.Encoding.UTF8.GetString(raw).Replace('\0', ' ');
                    if (MatchesWildStarClient(cls))
                        return true;
                }
            }
            finally
            {
                if (prop != IntPtr.Zero)
                    _xfree!(prop);
            }
        }

        return false;
    }

    static bool MatchesWildStarClient(string text) =>
        text.Contains("wildstar", StringComparison.OrdinalIgnoreCase)
        && !text.Contains("launcher", StringComparison.OrdinalIgnoreCase);

    unsafe bool QueryCursorVisible()
    {
        if (_getCursorImage is null)
            return false;

        IntPtr imgPtr = _getCursorImage(_display);
        if (imgPtr == IntPtr.Zero)
            return true;

        try
        {
            var img = Marshal.PtrToStructure<XFixesCursorImage>(imgPtr);
            if (img.width == 0 || img.height == 0 || img.pixels == IntPtr.Zero)
                return false;

            int pixelCount = Math.Min(img.width * img.height, 256 * 256);
            for (int i = 0; i < pixelCount; i++)
            {
                ulong argb = (ulong)Marshal.ReadIntPtr(img.pixels, i * IntPtr.Size);
                if (((argb >> 24) & 0xFF) != 0)
                    return true;
            }
            return false;
        }
        finally
        {
            _xfree!(imgPtr);
        }
    }

    public void KeyDown(VirtualKey key)
    {
        if (_display == IntPtr.Zero || !_heldKeys.Add(key))
            return;
        if (ResolveKeycode(key) is { } code && code != 0)
        {
            _fakeKey!(_display, code, 1, 0);
            _flush!(_display);
        }
    }

    public void KeyUp(VirtualKey key)
    {
        if (_display == IntPtr.Zero || !_heldKeys.Remove(key))
            return;
        if (ResolveKeycode(key) is { } code && code != 0)
        {
            _fakeKey!(_display, code, 0, 0);
            _flush!(_display);
        }
    }

    public void MouseMove(int dx, int dy)
    {
        if (_display == IntPtr.Zero || (dx == 0 && dy == 0))
            return;
        _fakeRelMotion!(_display, dx, dy, 0);
        _flush!(_display);
    }

    public void MouseDown(MouseButton button)
    {
        if (_display == IntPtr.Zero || !_heldMouse.Add(button))
            return;
        _fakeButton!(_display, ToXButton(button), 1, 0);
        _flush!(_display);
    }

    public void MouseUp(MouseButton button)
    {
        if (_display == IntPtr.Zero || !_heldMouse.Remove(button))
            return;
        _fakeButton!(_display, ToXButton(button), 0, 0);
        _flush!(_display);
    }

    public void MouseWheel(int delta)
    {
        if (_display == IntPtr.Zero || delta == 0)
            return;
        uint btn = delta > 0 ? 4u : 5u;
        _fakeButton!(_display, btn, 1, 0);
        _fakeButton(_display, btn, 0, 0);
        _flush!(_display);
    }

    public void ReleaseAll()
    {
        if (_display == IntPtr.Zero || (_heldKeys.Count == 0 && _heldMouse.Count == 0))
            return;

        foreach (VirtualKey key in _heldKeys)
        {
            if (ResolveKeycode(key) is { } code && code != 0)
                _fakeKey!(_display, code, 0, 0);
        }
        _heldKeys.Clear();

        foreach (MouseButton btn in _heldMouse)
            _fakeButton!(_display, ToXButton(btn), 0, 0);
        _heldMouse.Clear();

        _flush!(_display);
    }

    uint? ResolveKeycode(VirtualKey key)
    {
        if (_keycodeCache.TryGetValue(key, out uint cached))
            return cached;
        nuint sym = ToXKeysym(key);
        if (sym == 0)
            return null;
        uint code = _keysymToKeycode!(_display, sym);
        _keycodeCache[key] = code;
        return code;
    }

    static uint ToXButton(MouseButton btn) => btn switch
    {
        MouseButton.Left => 1,
        MouseButton.Middle => 2,
        MouseButton.Right => 3,
        _ => 1,
    };

    static nuint ToXKeysym(VirtualKey key) => key switch
    {
        VirtualKey.W => 0x0077,
        VirtualKey.A => 0x0061,
        VirtualKey.S => 0x0073,
        VirtualKey.D => 0x0064,
        VirtualKey.F => 0x0066,
        VirtualKey.G => 0x0067,
        VirtualKey.M => 0x006D,
        VirtualKey.R => 0x0072,
        VirtualKey.T => 0x0074,
        VirtualKey.V => 0x0076,
        VirtualKey.X => 0x0078,
        VirtualKey.Z => 0x007A,
        >= VirtualKey.D0 and <= VirtualKey.D9 => (nuint)(0x0030 + ((int)key - (int)VirtualKey.D0)),
        VirtualKey.Space => 0x0020,
        VirtualKey.LeftShift => 0xFFE1,
        VirtualKey.LeftCtrl => 0xFFE3,
        VirtualKey.LeftAlt => 0xFFE9,
        VirtualKey.Tab => 0xFF09,
        VirtualKey.Escape => 0xFF1B,
        VirtualKey.Enter => 0xFF0D,
        VirtualKey.NumLock => 0xFF7F,
        VirtualKey.F1 => 0xFFBE,
        >= VirtualKey.F13 and <= VirtualKey.F24 => (nuint)(0xFFCA + ((int)key - (int)VirtualKey.F13)),
        VirtualKey.Up => 0xFF52,
        VirtualKey.Down => 0xFF54,
        VirtualKey.Left => 0xFF51,
        VirtualKey.Right => 0xFF53,
        _ => 0,
    };

    static bool TryLoadAny(out IntPtr handle, params string[] names)
    {
        foreach (string n in names)
        {
            if (NativeLibrary.TryLoad(n, out handle))
                return true;
        }
        handle = IntPtr.Zero;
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

    void CleanupLibs()
    {
        if (_xfixesLib != IntPtr.Zero) NativeLibrary.Free(_xfixesLib);
        if (_xtstLib != IntPtr.Zero) NativeLibrary.Free(_xtstLib);
        if (_x11Lib != IntPtr.Zero) NativeLibrary.Free(_x11Lib);
    }

    public void Dispose()
    {
        ReleaseAll();
        if (_display != IntPtr.Zero && _closeDisplay is not null)
            _closeDisplay(_display);
        CleanupLibs();
    }

    [StructLayout(LayoutKind.Sequential)]
    struct XFixesCursorImage
    {
        public short x;
        public short y;
        public ushort width;
        public ushort height;
        public ushort xhot;
        public ushort yhot;
        public nuint cursor_serial;
        public IntPtr pixels;
        public nuint atom;
        public IntPtr name;
    }
}
