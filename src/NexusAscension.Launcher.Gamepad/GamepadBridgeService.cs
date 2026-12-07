using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.Gamepad.Platforms.Linux;
using NexusAscension.Launcher.Gamepad.Platforms.Windows;

namespace NexusAscension.Launcher.Gamepad;

/// <summary>
/// Manages the 250 Hz controller-to-game bridge background loop, controller hot-plug probing,
/// and guaranteed release of all synthetic keys/mouse buttons when stopped or unfocused.
/// </summary>
public sealed class GamepadBridgeService : IDisposable
{
    readonly LauncherConfig _config;
    readonly Func<int?> _gamePidProvider;
    readonly IGamepadReader _reader;
    readonly IGameWindowMonitor _windowMonitor;
    readonly IInputSink _sink;
    readonly GamepadTranslator _translator = new();
    readonly object _readerLock = new();
    readonly object _lifecycleLock = new();

    CancellationTokenSource? _cts;
    Thread? _thread;
    bool _disposed;

    public ControllerInfo? ConnectedController { get; private set; }
    public bool IsRunning => _thread is { IsAlive: true };

    public event Action<ControllerInfo?>? ControllerChanged;

    public GamepadBridgeService(
        LauncherConfig config,
        Func<int?> gamePidProvider,
        IGamepadReader reader,
        IGameWindowMonitor windowMonitor,
        IInputSink sink)
    {
        _config = config ?? throw new ArgumentNullException(nameof(config));
        _gamePidProvider = gamePidProvider ?? throw new ArgumentNullException(nameof(gamePidProvider));
        _reader = reader ?? throw new ArgumentNullException(nameof(reader));
        _windowMonitor = windowMonitor ?? throw new ArgumentNullException(nameof(windowMonitor));
        _sink = sink ?? throw new ArgumentNullException(nameof(sink));
    }

    public static GamepadBridgeService CreateForPlatform(LauncherConfig config, Func<int?> gamePidProvider)
    {
        if (OperatingSystem.IsWindows())
        {
            var win = new WindowsInputPlatform();
            return new GamepadBridgeService(config, gamePidProvider, new WindowsGamepadReader(), win, win);
        }
        if (OperatingSystem.IsLinux())
        {
            var linux = new LinuxInputPlatform();
            return new GamepadBridgeService(config, gamePidProvider, new LinuxGamepadReader(), linux, linux);
        }

        var noop = new NoOpPlatform();
        return new GamepadBridgeService(config, gamePidProvider, noop, noop, noop);
    }

    public ControllerInfo? ProbeController()
    {
        if (_disposed)
            return null;

        ControllerInfo? info;
        lock (_readerLock)
        {
            _ = _reader.Poll();
            info = _reader.ActiveController;
        }
        UpdateControllerInfo(info);
        return info;
    }

    public void Start()
    {
        lock (_lifecycleLock)
        {
            if (_disposed || IsRunning)
                return;

            _cts = new CancellationTokenSource();
            var ct = _cts.Token;
            _thread = new Thread(() => RunLoop(ct))
            {
                IsBackground = true,
                Name = "NexusGamepadBridge",
                Priority = ThreadPriority.AboveNormal,
            };
            _thread.Start();
        }
    }

    public void Stop()
    {
        Thread? thread;
        CancellationTokenSource? cts;
        lock (_lifecycleLock)
        {
            thread = _thread;
            cts = _cts;
            _thread = null;
            _cts = null;
        }

        if (cts is not null)
        {
            cts.Cancel();
            thread?.Join(TimeSpan.FromMilliseconds(500));
            cts.Dispose();
        }

        lock (_readerLock)
        {
            _translator.Reset(_sink);
        }
    }

    void RunLoop(CancellationToken ct)
    {
        bool winTimerActive = OperatingSystem.IsWindows() && TryTimeBeginPeriod(1);
        long lastStamp = Stopwatch.GetTimestamp();

        try
        {
            while (!ct.IsCancellationRequested)
            {
                long now = Stopwatch.GetTimestamp();
                double dtSec = (double)(now - lastStamp) / Stopwatch.Frequency;
                lastStamp = now;
                TimeSpan dt = TimeSpan.FromSeconds(Math.Clamp(dtSec, 0.001, 0.050));

                try
                {
                    GamepadState state;
                    ControllerInfo? info;
                    lock (_readerLock)
                    {
                        state = _reader.Poll();
                        info = state.Connected ? _reader.ActiveController : null;
                        UpdateControllerInfo(info);

                        GameFocusState focus = _windowMonitor.Query(_gamePidProvider());
                        GamepadConfig cfg = _config.Gamepad ?? new GamepadConfig();
                        _translator.Update(state, focus, cfg, dt, _sink);
                    }
                }
                catch
                {
                    // Never allow transient platform polling failures to crash the launcher.
                }

                Thread.Sleep(4);
            }
        }
        finally
        {
            lock (_readerLock)
            {
                _translator.Reset(_sink);
            }
            if (winTimerActive && OperatingSystem.IsWindows())
                TryTimeEndPeriod(1);
        }
    }

    void UpdateControllerInfo(ControllerInfo? info)
    {
        if (Equals(ConnectedController, info))
            return;
        ConnectedController = info;
        ControllerChanged?.Invoke(info);
    }

    public void Dispose()
    {
        if (_disposed)
            return;
        _disposed = true;
        Stop();
        lock (_readerLock)
        {
            _reader.Dispose();
            _windowMonitor.Dispose();
            if (!ReferenceEquals(_windowMonitor, _sink))
                _sink.Dispose();
        }
    }

    [DllImport("winmm.dll")]
    static extern uint timeBeginPeriod(uint uPeriod);

    [DllImport("winmm.dll")]
    static extern uint timeEndPeriod(uint uPeriod);

    [SupportedOSPlatform("windows")]
    static bool TryTimeBeginPeriod(uint ms)
    {
        try { return timeBeginPeriod(ms) == 0; }
        catch { return false; }
    }

    [SupportedOSPlatform("windows")]
    static void TryTimeEndPeriod(uint ms)
    {
        try { _ = timeEndPeriod(ms); }
        catch { }
    }

    sealed class NoOpPlatform : IGamepadReader, IGameWindowMonitor, IInputSink
    {
        public ControllerInfo? ActiveController => null;
        public GamepadState Poll() => default;
        public GameFocusState Query(int? gameProcessId) => default;
        public void KeyDown(VirtualKey key) { }
        public void KeyUp(VirtualKey key) { }
        public void MouseMove(int dx, int dy) { }
        public void MouseDown(MouseButton button) { }
        public void MouseUp(MouseButton button) { }
        public void MouseWheel(int delta) { }
        public void ReleaseAll() { }
        public void Dispose() { }
    }
}
