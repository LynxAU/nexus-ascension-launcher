using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.ViewModels;

public partial class MainViewModel
{
    // A response or a confirmation from a previous login must never target the next account.
    int _templateSession;
    [ObservableProperty] TemplateCharacterViewModel? templates;
    public bool HasTemplates => Templates != null;
    public bool IsTemplatesTab => ActiveTab == "templates" && HasTemplates;

    partial void OnTemplatesChanged(TemplateCharacterViewModel? value)
    {
        if (value is null && ActiveTab == "templates") ActiveTab = "play";
        OnPropertyChanged(nameof(HasTemplates));
        OnPropertyChanged(nameof(IsTemplatesTab));
    }

    void ClearTemplates()
    {
        _templateSession++;
        Templates = null;
    }

    partial void OnIsLoggedInChanged(bool value)
    {
        if (!value) ClearTemplates();
        Preferences?.UpdateAccount(Profile, value ? AccountName : null, Account.SecretStoreKind,
            value && !IsPreview ? SignOutAsync : null);
    }

    async Task LoadTemplatesAsync()
    {
        ClearTemplates();
        int session = _templateSession;
        var account = Account;
        var result = await account.TemplateCatalogAsync();
        if (session != _templateSession) return;
        if (result.Revoked)
        {
            SignInExpired();
            return;
        }
        if (result.Value is not { Available: true } catalog) return;
        Templates = new TemplateCharacterViewModel(catalog, async request =>
        {
            if (session != _templateSession)
                return new(null, "Sign in again to create a character.");
            var reply = await account.CreateTemplateAsync(request);
            if (session == _templateSession)
            {
                if (reply.Revoked) SignInExpired();
                else if (reply.Error is { } err && AscensionAuthClient.IsTemplateAccessDenied(err))
                {
                    ClearTemplates();
                    PlayStatus = err;
                }
            }
            return reply;
        });
    }

    void SignInExpired()
    {
        IsLoggedIn = false;
        AccountName = null;
        SyncBugScreenshotWatcher();
        PlayStatus = "Your sign-in expired. Sign in again.";
    }
}
