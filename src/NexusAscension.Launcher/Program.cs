using Avalonia;
using System;

namespace NexusAscension.Launcher;

sealed class Program
{
    /// <summary>
    ///   NexusAscension.Launcher [--profile &lt;id&gt;] [--no-update]
    /// --profile picks a server profile (public, local, or one from config.json) for this run only; Settings saves a
    /// choice for good.
    /// </summary>
    [STAThread]
    public static int Main(string[] args)
    {
        if (StartupOptions.Parse(args) is { } error)
        {
            Console.Error.WriteLine(error);
            return 2;
        }
        return BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    // Avalonia configuration, don't remove; also used by visual designer.
    public static AppBuilder BuildAvaloniaApp()
        => AppBuilder.Configure<App>()
            .UsePlatformDetect()
#if DEBUG
            .WithDeveloperTools()
#endif
            .WithInterFont()
            .LogToTrace();
}

/// <summary>Command-line options. The client's command line is never part of this, and nothing here is logged.</summary>
public static class StartupOptions
{
    /// <summary>The server profile id from <c>--profile</c>, or null.</summary>
    public static string? Profile { get; private set; }

    /// <summary><c>--no-update</c>: don't check for a launcher update this run.</summary>
    public static bool NoUpdate { get; private set; }

    /// <summary>Null on success; otherwise the usage error.</summary>
    public static string? Parse(string[] args)
    {
        for (int i = 0; i < args.Length; i++)
        {
            string a = args[i];
            if (a.StartsWith("--profile=", StringComparison.Ordinal))
                Profile = a["--profile=".Length..];
            else if (a == "--profile" && i + 1 < args.Length)
                Profile = args[++i];
            else if (a == "--no-update")
                NoUpdate = true;
            else if (a is "--help" or "-h" or "/?")
                return "usage: NexusAscension.Launcher [--profile <id>] [--no-update]   (built in: public, local)";
            // anything else is ignored: a desktop shortcut or the OS may add arguments of its own
        }
        return null;
    }
}
