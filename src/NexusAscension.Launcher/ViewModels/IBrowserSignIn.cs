using CommunityToolkit.Mvvm.Input;

namespace NexusAscension.Launcher.ViewModels;

public interface IBrowserSignIn
{
    bool Busy { get; }
    bool GoogleAvailable { get; }
    bool DiscordAvailable { get; }
    string DiscordLabel { get; }
    string GoogleLabel { get; }
    bool WaitingForBrowser { get; }
    string BrowserPrompt { get; }
    IAsyncRelayCommand GoogleSignInCommand { get; }
    IAsyncRelayCommand DiscordSignInCommand { get; }
    IRelayCommand CancelBrowserCommand { get; }
}
