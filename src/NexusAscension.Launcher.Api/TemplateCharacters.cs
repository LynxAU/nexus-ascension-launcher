using System.Net;
using System.Net.Http.Json;
using System.Text.Json;

namespace NexusAscension.Launcher.Api;

public sealed record TemplateZone(string Slug, string Name, int FactionId, int Level, long Credits, bool GrantsMount)
{
    public override string ToString() => $"{Name}   ·   Level {Level}";
}

public sealed record TemplateCatalog(bool Enabled, TemplateZone[] Zones, bool? Allowed = null, bool CreditsOncePerZone = false)
{
    public bool Available => Enabled && Allowed != false && Zones is { Length: > 0 }
        && Zones.All(z => z is { FactionId: 166 or 167, Level: >= 1 and <= 50, Credits: >= 0 }
            && !string.IsNullOrWhiteSpace(z.Slug) && !string.IsNullOrWhiteSpace(z.Name))
        && Zones.DistinctBy(z => z.Slug).Count() == Zones.Length;
}

public sealed record TemplateRequest(string Name, int Race, int Class, int Path, string Zone, int Sex);
public sealed record CreatedCharacter(ulong Id, string Name, string Zone, int Level, long? Credits = null, bool? CreditsOncePerZone = null);

public sealed partial class AscensionAuthClient
{
    const string TemplatePath = "v1/launcher/template-characters";
    public const string TemplatesForbidden = "Character templates are unavailable for this account.";
    public const string TemplatesAlphaOnly = "Character templates require Alpha Pack access.";
    public const string TemplatesDisabled = "Character templates are currently disabled on this realm.";
    public const string CreationUnconfirmed = "Creation could not be confirmed. Check character select before trying again.";

    public static bool IsTemplateAccessDenied(string? error) => error is TemplatesForbidden or TemplatesAlphaOnly or TemplatesDisabled;
    static readonly JsonSerializerOptions TemplateJson = new() { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower };

    public Task<AscensionResult<TemplateCatalog>> TemplateCatalogAsync(string id, string secret, CancellationToken ct = default) =>
        TemplateCall<TemplateCatalog>(id, secret, null, ct);

    public Task<AscensionResult<CreatedCharacter>> CreateTemplateAsync(string id, string secret, TemplateRequest input,
        CancellationToken ct = default) => TemplateCall<CreatedCharacter>(id, secret, input, ct);

    // A POST may have committed when its reply is lost. Never retry it automatically.
    async Task<AscensionResult<T>> TemplateCall<T>(string id, string secret, TemplateRequest? input, CancellationToken ct)
        where T : class
    {
        string fallback = input is null ? "Couldn't load character templates." : CreationUnconfirmed;
        try
        {
            using var request = new HttpRequestMessage(input is null ? HttpMethod.Get : HttpMethod.Post, TemplatePath);
            request.Headers.Authorization = BearerDevice(id, secret);
            if (input is not null)
                request.Content = new StringContent(JsonSerializer.Serialize(input, TemplateJson), System.Text.Encoding.UTF8, "application/json");
            using var response = await _http.SendAsync(request, ct);
            if (response.StatusCode == (input is null ? HttpStatusCode.OK : HttpStatusCode.Created))
            {
                T? value = await response.Content.ReadFromJsonAsync<T>(TemplateJson, ct);
                if (value is TemplateCatalog { Available: true } ||
                    value is CreatedCharacter { Id: > 0, Level: > 0 } created && input is not null &&
                    created.Zone == input.Zone && string.Equals(created.Name, input.Name, StringComparison.OrdinalIgnoreCase))
                    return new(value, null);
                return new(null, fallback);
            }
            // A proxy or older server may return a generic 401 for this optional endpoint.
            // Forget a saved login only when authd explicitly invalidates the device.
            if (response.StatusCode == HttpStatusCode.Unauthorized)
            {
                var error = await ReadErrorAsync(response, ct);
                return new(null, "Sign in again to create a character.", error?.Error is "device_revoked" or "device_expired");
            }
            if (response.StatusCode == HttpStatusCode.Forbidden)
            {
                var error = await ReadErrorAsync(response, ct);
                return new(null, error?.Error switch
                {
                    "template_characters_disabled" => TemplatesDisabled,
                    "alpha_tester_required" => TemplatesAlphaOnly,
                    _ => TemplatesForbidden,
                });
            }
            if (response.StatusCode == HttpStatusCode.TooManyRequests)
                return new(null, "Too many requests. Wait a moment before trying again.");
            return new(null, (await ReadErrorAsync(response, ct))?.Error switch
            {
                "name_taken" => "That name is taken. Try a different one.",
                "invalid_name" => "Use 2–32 letters with single spaces between words.",
                "character_limit" => "Your character slots are full on this realm.",
                "unknown_zone" or "wrong_faction" => "Choose another starting zone for your faction.",
                "invalid_race_class" or "unknown_class" or "unknown_race" or "invalid_sex" or "invalid_path" =>
                    "This combination isn't available. Check your race, class and path.",
                _ => fallback
            });
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return new(null, fallback);
        }
        catch (Exception ex) when (ex is HttpRequestException or JsonException or NotSupportedException or IOException)
        {
            return new(null, fallback);
        }
    }
}
