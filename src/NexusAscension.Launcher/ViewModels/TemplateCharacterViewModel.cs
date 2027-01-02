using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.ViewModels;

public sealed record CharacterOption(int Id, string Label)
{
    public override string ToString() => Label;
}

/// <summary>Build 16042 CharacterCreation.tbl, enabled XP-zero rows without account entitlements.
/// The server supplies the allowed zones and owns validation, equipment and slot allocation.</summary>
public sealed partial class TemplateCharacterViewModel : ViewModelBase
{
    static readonly CharacterOption[] AllFactions = [new(167, "Exile"), new(166, "Dominion")];
    static readonly CharacterOption[] Exiles = [new(1, "Human"), new(3, "Granok"), new(4, "Aurin"), new(16, "Mordesh")];
    static readonly CharacterOption[] Dominion = [new(1, "Cassian"), new(5, "Draken"), new(12, "Mechari"), new(13, "Chua")];
    static readonly CharacterOption[] AllClasses = [new(1, "Warrior"), new(2, "Engineer"), new(3, "Esper"),
        new(4, "Medic"), new(5, "Stalker"), new(7, "Spellslinger")];
    static readonly CharacterOption[] AllSexes = [new(0, "Male"), new(1, "Female")];
    public CharacterOption[] Paths { get; } = [new(0, "Soldier"), new(1, "Settler"), new(2, "Scientist"), new(3, "Explorer")];
    public CharacterOption[] Factions { get; }
    public CharacterOption[] Races => IsExile ? Exiles : Dominion;
    public CharacterOption[] Sexes => Race?.Id == 13 ? [AllSexes[0]] : AllSexes;
    public bool IsExile => Faction?.Id == 167;
    public CharacterOption[] Classes => AllClasses.Where(c => Race?.Id switch
    {
        1 => true,
        3 => c.Id is 1 or 2 or 4,
        4 => c.Id is 3 or 5 or 7,
        16 => c.Id != 3,
        5 => c.Id is 1 or 5 or 7,
        12 => c.Id is 1 or 2 or 4 or 5,
        13 => c.Id is 2 or 3 or 4 or 7,
        _ => false
    }).ToArray();
    public TemplateZone[] Zones => _zones.Where(z => z.FactionId == Faction?.Id).ToArray();

    readonly TemplateZone[] _zones;
    readonly Func<TemplateRequest, Task<AscensionResult<CreatedCharacter>>> _create;
    TemplateRequest? _review;
    bool _oncePerZone;
    readonly Dictionary<string, long> _nextCredits = new();
    long? _paid;

    public TemplateCharacterViewModel(TemplateCatalog catalog, Func<TemplateRequest, Task<AscensionResult<CreatedCharacter>>> create)
    {
        _create = create;
        _zones = catalog.Zones;
        _oncePerZone = catalog.CreditsOncePerZone;
        Factions = AllFactions.Where(f => _zones.Any(z => z.FactionId == f.Id)).ToArray();
        Faction = Factions.First();
        Path = Paths.First();
    }

    [ObservableProperty] string name = "";
    [ObservableProperty] CharacterOption? faction;
    [ObservableProperty] CharacterOption? race;
    [ObservableProperty] CharacterOption? sex;
    [ObservableProperty] CharacterOption? characterClass;
    [ObservableProperty] CharacterOption? path;
    [ObservableProperty] TemplateZone? zone;
    [ObservableProperty] string? error;
    [ObservableProperty] bool reviewing;
    [ObservableProperty] bool sending;
    [ObservableProperty] bool created;

    partial void OnFactionChanged(CharacterOption? value)
    {
        if (value is null) return;
        OnPropertyChanged(nameof(IsExile));
        OnPropertyChanged(nameof(Races));
        OnPropertyChanged(nameof(Zones));
        Race = Races[0];
        Zone = Zones[0];
    }

    partial void OnRaceChanged(CharacterOption? value)
    {
        if (value is null) return;
        var previous = CharacterClass;
        var oldSex = Sex;
        OnPropertyChanged(nameof(Classes));
        OnPropertyChanged(nameof(Sexes));
        CharacterClass = Classes.Contains(previous) ? previous : Classes[0];
        Sex = Sexes.Contains(oldSex) ? oldSex : Sexes[0];
    }

    public string Summary => $"{Race} {CharacterClass}   ·   {Path}";
    public string Title => string.IsNullOrWhiteSpace(Name) ? "Your character" : Name;
    static string FormatCredits(long copper) => string.Join(" ", new[]
    {
        copper >= 10000 ? $"{copper / 10000}g" : "",
        copper / 100 % 100 > 0 ? $"{copper / 100 % 100}s" : "",
        copper % 100 > 0 || copper == 0 ? $"{copper % 100}c" : "",
    }.Where(part => part.Length > 0));

    long CreditsFor(TemplateZone z) => Created && _paid is { } paid
        ? paid : _nextCredits.GetValueOrDefault(z.Slug, z.Credits);

    public string StartingGear => Zone is { } z
        ? $"Green gear   ·   4 bags   ·   {FormatCredits(CreditsFor(z))}" + (z.GrantsMount ? "   ·   Mount" : "")
        : "";
    public string? NameError => Name is not { Length: >= 2 and <= 32 } || Name.Trim() != Name ||
        Name.Contains("  ") || Name.Any(c => !char.IsAsciiLetter(c) && c != ' ')
        ? "Use 2–32 letters with single spaces between names." : null;
    public bool Editable => !Sending && !Created && !Reviewing;
    public bool CanEditReview => Reviewing && !Sending;
    public string ActionLabel => Sending ? "Creating…" : Created ? "Create another" : Reviewing ? "Confirm creation" : "Review character";
    public string Hint => Error ?? (Created ? "Ready to play. Select your new character at login."
        : Sending ? "Waiting for the realm…" : Reviewing && _oncePerZone ? "Uses one slot. Starting money is granted once per zone on this account."
        : Reviewing ? "Confirm to use one character slot on this account."
        : NameError ?? "Your existing characters will stay unchanged.");

    protected override void OnPropertyChanged(System.ComponentModel.PropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);
        switch (e.PropertyName)
        {
            case nameof(Name): case nameof(Faction): case nameof(Race): case nameof(CharacterClass):
            case nameof(Path): case nameof(Sex): case nameof(Zone):
                Error = null;
                if (!Sending) Reviewing = false;
                OnPropertyChanged(nameof(Summary));
                OnPropertyChanged(nameof(Title));
                OnPropertyChanged(nameof(StartingGear));
                break;
            case nameof(Reviewing): case nameof(Created): case nameof(Sending):
                if (e.PropertyName == nameof(Created)) OnPropertyChanged(nameof(StartingGear));
                OnPropertyChanged(nameof(Editable));
                OnPropertyChanged(nameof(CanEditReview));
                OnPropertyChanged(nameof(ActionLabel));
                break;
            case nameof(Error): break;
            default: return;
        }
        OnPropertyChanged(nameof(Hint));
        SubmitCommand.NotifyCanExecuteChanged();
    }

    TemplateRequest? Selection() =>
        NameError == null && Zone != null && Zones.Contains(Zone) && Race != null && Races.Contains(Race)
        && CharacterClass != null && Classes.Contains(CharacterClass) && Path != null && Paths.Contains(Path)
        && Sex != null && Sexes.Contains(Sex)
            ? new(Name, Race.Id, CharacterClass.Id, Path.Id, Zone.Slug, Sex.Id) : null;

    bool CanSubmit() => !Sending && (Created || Selection() != null);

    [RelayCommand]
    void Edit() => Reviewing = false;

    [RelayCommand(CanExecute = nameof(CanSubmit))]
    async Task Submit()
    {
        if (Sending) return;
        if (Created)
        {
            Name = "";
            Created = false;
            return;
        }
        if (Selection() is not { } request) return;
        Error = null;
        if (!Reviewing || _review != request)
        {
            _review = request;
            Reviewing = true;
            return;
        }
        Sending = true;
        try
        {
            var result = await _create(request);
            // The server settles the wallet at creation, even if another session claimed it first.
            if (result.Success && result.Value is { } character)
            {
                _paid = character.Credits;
                _oncePerZone = character.CreditsOncePerZone ?? _oncePerZone;
                if (_oncePerZone) _nextCredits[request.Zone] = 0;
                else if (_paid is { } paid) _nextCredits[request.Zone] = paid;
            }
            Created = result.Success;
            Error = result.Error;
        }
        finally
        {
            Reviewing = false;
            Sending = false;
        }
    }
}
