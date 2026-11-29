namespace NexusAscension.Launcher.Core;

/// <summary>
/// The sign-up form's own checks, so most mistakes are caught before a request. Each returns the message to show, or null
/// when the value is fine. The server enforces the real rules (account-name charset and reserved names, the common-password
/// list) and its answer is shown too.
/// </summary>
public static class SignUpValidation
{
    public const int MinPasswordLength = 10;
    public const int MaxPasswordLength = 128;

    public static string? Name(string name)
        => name.Trim().Length == 0 ? "Choose an account name." : null;

    public static string? Email(string email)
    {
        email = email.Trim();
        if (email.Length == 0)
            return "Enter your email address.";
        int at = email.IndexOf('@');
        if (email.Length > 254 || at <= 0 || at != email.LastIndexOf('@') || email.Any(char.IsWhiteSpace))
            return "That doesn't look like a valid email address.";
        string domain = email[(at + 1)..];
        if (domain.Length < 3 || !domain.Contains('.') || domain.StartsWith('.') || domain.EndsWith('.') || domain.Contains(".."))
            return "That doesn't look like a valid email address.";
        return null;
    }

    public static string? Password(string password)
        => password.Length < MinPasswordLength ? $"Use at least {MinPasswordLength} characters."
         : password.Length > MaxPasswordLength ? $"Use at most {MaxPasswordLength} characters."
         : null;

    public static string? Confirm(string password, string confirm)
        => confirm != password ? "The two passwords don't match." : null;
}
