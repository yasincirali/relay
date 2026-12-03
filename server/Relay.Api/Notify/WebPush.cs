using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Relay.Api.Notify;

/// <summary>Web Push aboneliği (tarayıcının PushSubscription.toJSON() biçimi).</summary>
public sealed record PushSubscription(string Endpoint, string P256dh, string Auth);

/// <summary>
/// Web Push gönderimi: RFC 8291 (aes128gcm şifreleme) + RFC 8292 (VAPID). Dış paket yok; .NET'in
/// ECDH/HKDF/AES-GCM'i yeter. iPhone'da Ana Ekran web uygulaması da bu yolla bildirim alır (§08).
/// </summary>
public sealed class WebPush(string vapidPublicKey, string vapidPrivateKey, string subject)
{
    public string PublicKey => vapidPublicKey;

    // Tarayıcıların push servisleri. İstemcinin verdiği adrese körlemesine istek atılmaz (SSRF, §09).
    static readonly string[] AllowedHostSuffixes =
    {
        "fcm.googleapis.com", "push.services.mozilla.com", "push.apple.com", "notify.windows.com",
    };

    public static bool EndpointAllowed(string endpoint) =>
        Uri.TryCreate(endpoint, UriKind.Absolute, out var u) && u.Scheme == "https" && u.IsDefaultPort &&
        AllowedHostSuffixes.Any(s => u.Host == s || u.Host.EndsWith("." + s, StringComparison.Ordinal));

    public static (string PublicKey, string PrivateKey) GenerateVapidKeys()
    {
        using var ec = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var p = ec.ExportParameters(true);
        return (B64.Encode(Uncompressed(p.Q)), B64.Encode(p.D!));
    }

    public HttpRequestMessage BuildRequest(PushSubscription sub, object payload, string? topic, TimeSpan ttl)
    {
        if (!EndpointAllowed(sub.Endpoint)) throw new ArgumentException("izin verilmeyen push adresi");
        var body = Encrypt(JsonSerializer.SerializeToUtf8Bytes(payload), B64.Decode(sub.P256dh), B64.Decode(sub.Auth));
        var req = new HttpRequestMessage(HttpMethod.Post, sub.Endpoint) { Content = new ByteArrayContent(body) };
        req.Content.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream");
        req.Content.Headers.ContentEncoding.Add("aes128gcm");
        req.Headers.TryAddWithoutValidation("TTL", ((int)ttl.TotalSeconds).ToString());
        req.Headers.TryAddWithoutValidation("Urgency", "normal");
        // Aynı konulu, henüz teslim edilmemiş bildirim yenisiyle değişir: tekrarlar birleşir (§08).
        if (topic is not null) req.Headers.TryAddWithoutValidation("Topic", topic);
        var aud = new Uri(sub.Endpoint).GetLeftPart(UriPartial.Authority);
        req.Headers.TryAddWithoutValidation("Authorization", $"vapid t={VapidJwt(aud)}, k={vapidPublicKey}");
        return req;
    }

    string VapidJwt(string audience)
    {
        var header = B64.Encode("""{"typ":"JWT","alg":"ES256"}"""u8.ToArray());
        var claims = B64.Encode(JsonSerializer.SerializeToUtf8Bytes(new Dictionary<string, object>
        {
            ["aud"] = audience,
            ["exp"] = DateTimeOffset.UtcNow.AddHours(12).ToUnixTimeSeconds(),
            ["sub"] = subject,
        }));
        var pub = B64.Decode(vapidPublicKey);
        using var ec = ECDsa.Create(new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            D = B64.Decode(vapidPrivateKey),
            Q = new ECPoint { X = pub[1..33], Y = pub[33..65] },
        });
        // .NET'in varsayılan imza biçimi IEEE P1363 (r||s), JWS'in istediği de bu.
        var sig = ec.SignData(Encoding.ASCII.GetBytes($"{header}.{claims}"), HashAlgorithmName.SHA256);
        return $"{header}.{claims}.{B64.Encode(sig)}";
    }

    /// <summary>RFC 8291 §3-4: tek kayıt, rs=4096. Gövde 3993 baytı geçmez (bildirim metni kısa).</summary>
    public static byte[] Encrypt(byte[] plaintext, byte[] uaPublic, byte[] authSecret, byte[]? salt = null, ECDiffieHellman? serverKey = null)
    {
        if (uaPublic.Length != 65 || authSecret.Length != 16) throw new ArgumentException("abonelik anahtarı geçersiz");
        if (plaintext.Length > 3993) throw new ArgumentException("bildirim gövdesi çok uzun");
        using var asKey = serverKey ?? ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);
        var asPublic = Uncompressed(asKey.ExportParameters(false).Q);
        using var ua = ECDiffieHellman.Create(new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            Q = new ECPoint { X = uaPublic[1..33], Y = uaPublic[33..65] },
        });
        var shared = asKey.DeriveRawSecretAgreement(ua.PublicKey);
        var keyInfo = Concat("WebPush: info\0"u8.ToArray(), uaPublic, asPublic);
        var ikm = HKDF.DeriveKey(HashAlgorithmName.SHA256, shared, 32, authSecret, keyInfo);
        salt ??= RandomNumberGenerator.GetBytes(16);
        var cek = HKDF.DeriveKey(HashAlgorithmName.SHA256, ikm, 16, salt, "Content-Encoding: aes128gcm\0"u8.ToArray());
        var nonce = HKDF.DeriveKey(HashAlgorithmName.SHA256, ikm, 12, salt, "Content-Encoding: nonce\0"u8.ToArray());

        var padded = Concat(plaintext, new byte[] { 2 }); // son kayıt ayracı
        var cipher = new byte[padded.Length];
        var tag = new byte[16];
        using (var gcm = new AesGcm(cek, 16)) gcm.Encrypt(nonce, padded, cipher, tag);

        var rs = new byte[] { 0, 0, 0x10, 0 }; // 4096
        return Concat(salt, rs, new[] { (byte)asPublic.Length }, asPublic, cipher, tag);
    }

    static byte[] Uncompressed(ECPoint q) => Concat(new byte[] { 4 }, q.X!, q.Y!);
    static byte[] Concat(params byte[][] parts) => parts.SelectMany(x => x).ToArray();
}

public static class B64
{
    public static string Encode(byte[] b) => Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    public static byte[] Decode(string s)
    {
        s = s.Replace('-', '+').Replace('_', '/');
        return Convert.FromBase64String(s.PadRight(s.Length + (4 - s.Length % 4) % 4, '='));
    }
}
