namespace NexusAscension.Launcher.Core;

/// <summary>One language the client can run in: its <c>/lang</c> code and the name shown in Settings.</summary>
public sealed record GameLanguage(string Code, string Name, string PackName)
{
    public override string ToString() => Name;

    public static readonly GameLanguage English = new("en", "English", "ClientDataEN");
    public static readonly GameLanguage German = new("de", "Deutsch", "ClientDataDE");
    public static readonly GameLanguage French = new("fr", "Français", "ClientDataFR");

    /// <summary>Every language the client knows, English first.</summary>
    public static readonly IReadOnlyList<GameLanguage> All = [English, German, French];

    public static GameLanguage? Find(string? code) =>
        All.FirstOrDefault(l => string.Equals(l.Code, code?.Trim(), StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// The languages the install holds. The client takes its language only from <c>/lang</c> and mounts
    /// <c>Patch/ClientData{EN,DE,FR}.archive</c> with the matching text bin, so a language is installed when both
    /// its <c>.index</c> and <c>.archive</c> are in <c>Patch</c>.
    /// </summary>
    public static IReadOnlyList<GameLanguage> Installed(string? gameDir)
    {
        if (string.IsNullOrWhiteSpace(gameDir))
            return [];
        string patch = Path.Combine(gameDir, "Patch");
        if (!Directory.Exists(patch))
            return [];
        HashSet<string> files;
        try
        {
            files = new(Directory.EnumerateFiles(patch).Select(p => Path.GetFileName(p)!), StringComparer.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return [];
        }
        return [.. All.Where(l => files.Contains(l.PackName + ".index") && files.Contains(l.PackName + ".archive"))];
    }

    /// <summary>
    /// The language to start with: the saved one if the install holds it; otherwise English if present, else the
    /// first installed language. <paramref name="note"/> says why when the saved choice had to be replaced.
    /// With nothing installed (no game folder yet) the saved language, or English, is returned unchanged.
    /// </summary>
    public static GameLanguage Resolve(string? saved, IReadOnlyList<GameLanguage> installed, out string? note)
    {
        note = null;
        GameLanguage? want = Find(saved);
        if (installed.Count == 0)
            return want ?? English;
        if (want is not null && installed.Contains(want))
            return want;
        GameLanguage use = installed.Contains(English) ? English : installed[0];
        if (want is not null)
            note = $"{want.Name} isn't installed any more, so the game will start in {use.Name}.";
        return use;
    }
}
