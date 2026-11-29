using System;
using System.IO;
using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Threading;
using NexusAscension.Launcher;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;
using NexusAscension.Launcher.Views;

// Headless render of a launcher window to PNG with preview view models (no sign-in, network, timers or saved files),
// so the design can be reviewed without a display:
//   preview <output.png> [width] [height] [mode] [arg]
// mode: main (the news feed offline: its empty state), main-feed <feed.json> (cards from a feed file, e.g.
// docs/launcher-feed.example.json), login [error text], signup [server error text], signup-errors, settings [game path].
string output = args.Length > 0 ? args[0] : "preview.png";
int width = args.Length > 1 ? int.Parse(args[1]) : 1180;
int height = args.Length > 2 ? int.Parse(args[2]) : 720;
string mode = args.Length > 3 ? args[3] : "main";
string? extra = args.Length > 4 ? args[4] : null;

AppBuilder.Configure<App>()
    .UseSkia()
    .UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false })
    .WithInterFont()
    .SetupWithoutStarting();

// A throwaway launcher folder: nothing the preview does touches the real one.
string home = Path.Combine(Path.GetTempPath(), "nexus-ascension-preview");
Window window = mode switch
{
    "login" => new LoginDialog
    {
        DataContext = new LoginViewModel(null, (_, _) => System.Threading.Tasks.Task.CompletedTask)
        {
            Login = "ProbeUser",
            Error = extra,
            PreviewGoogle = true,
        }
    },
    "signup" => new SignUpDialog
    {
        DataContext = new SignUpViewModel(null, (_, _) => System.Threading.Tasks.Task.CompletedTask)
        {
            Name = "Probe_One", Email = "probe@example.com", Password = "correct horse 1", Confirm = "correct horse 1",
            Error = extra,
            PreviewGoogle = true,
        }
    },
    "signup-errors" => new SignUpDialog
    {
        DataContext = new SignUpViewModel(null, (_, _) => System.Threading.Tasks.Task.CompletedTask)
        {
            Name = "", Email = "probe.example.com", Password = "short", Confirm = "shorter", Submitted = true,
        }
    },
    "settings" => new SettingsDialog
    {
        DataContext = new SettingsViewModel(new LauncherConfig { GamePath = extra ?? "" }, null, ServerProfiles.Local,
            "ProbeUser", "the Secret Service (libsecret)", _ => System.Threading.Tasks.Task.CompletedTask,
            () => System.Threading.Tasks.Task.CompletedTask)
    },
    "main-feed" => new MainWindow(MainViewModel.CreatePreview(home,
        LauncherFeedClient.Clean(JsonSerializer.Deserialize<LauncherFeed>(File.ReadAllText(extra!))!))) { Width = width, Height = height },
    _ => new MainWindow(MainViewModel.CreatePreview(home)) { Width = width, Height = height },
};
window.Show();
for (int i = 0; i < 20; i++)
{
    Dispatcher.UIThread.RunJobs();
    AvaloniaHeadlessPlatform.ForceRenderTimerTick();
}
window.CaptureRenderedFrame()?.Save(output, Avalonia.Media.Imaging.PngBitmapEncoderOptions.Default);
Console.WriteLine($"wrote {output} ({mode})");
