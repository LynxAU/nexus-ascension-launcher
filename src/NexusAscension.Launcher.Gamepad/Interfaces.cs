namespace NexusAscension.Launcher.Gamepad;

public interface IGamepadReader : IDisposable
{
    ControllerInfo? ActiveController { get; }
    GamepadState Poll();
}

public interface IGameWindowMonitor : IDisposable
{
    GameFocusState Query(int? gameProcessId);
}

public interface IInputSink : IDisposable
{
    void KeyDown(VirtualKey key);
    void KeyUp(VirtualKey key);
    void MouseMove(int dx, int dy);
    void MouseDown(MouseButton button);
    void MouseUp(MouseButton button);
    void MouseWheel(int delta);
    void ReleaseAll();
}
