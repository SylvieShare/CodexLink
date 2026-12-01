using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace CodexLink.Server.Security;

/// Optional LAN-only endpoint. Its public certificate can be paired over the
/// existing authenticated loopback tunnel or transferred independently to a phone.
public sealed class LanHttps(Uri url, Uri? remote, X509Certificate2 certificate) : IDisposable
{
    public Uri Url { get; } = url;
    public Uri? Remote { get; } = remote;
    public X509Certificate2 Certificate { get; } = certificate;

    public static bool PrivateV4(IPAddress ip)
    {
        if (ip.AddressFamily != AddressFamily.InterNetwork) return false;
        var b = ip.GetAddressBytes();
        return b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168);
    }

    public static LanHttps? Open(Configuration configuration)
    {
        if (string.IsNullOrWhiteSpace(configuration.Value.LanHttpsUrl)) return null;
        var address = new Uri(configuration.Value.LanHttpsUrl);
        var local = new Uri(configuration.Value.ListenUrl);
        if (!local.IsLoopback || local.Scheme != "http" || address.Scheme != "https" ||
            address.AbsolutePath != "/" || address.Query.Length != 0 || address.Fragment.Length != 0 ||
            address.UserInfo.Length != 0 || !IPAddress.TryParse(address.Host, out var ip) || !PrivateV4(ip))
            throw new InvalidOperationException("Для домашнего HTTPS укажите частный IPv4 и оставьте обычный HTTP на петлевом адресе.");
        var remote = configuration.Value.RemoteHttpsUrl is { Length: > 0 } value ? new Uri(value) : null;
        if (remote is not null && (remote.Scheme != "https" || remote.AbsolutePath != "/" || remote.UserInfo.Length != 0 ||
            remote.Query.Length != 0 || remote.Fragment.Length != 0)) throw new InvalidOperationException("Некорректный адрес внешнего HTTPS.");
        var file = Path.Combine(configuration.DataDirectory, "lan-" + ip + (remote is null ? "" : "-" + Configuration.HashToken(remote.Host)[..10]) + ".pfx");
        if (!File.Exists(file))
        {
            using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
            var request = new CertificateRequest("CN=CodexLink LAN", key, HashAlgorithmName.SHA256);
            var san = new SubjectAlternativeNameBuilder(); san.AddIpAddress(ip);
            if (remote is not null) {
                if (IPAddress.TryParse(remote.Host, out var publicIp)) san.AddIpAddress(publicIp);
                else san.AddDnsName(remote.IdnHost);
            }
            request.CertificateExtensions.Add(san.Build());
            request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
            request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
            request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection { new("1.3.6.1.5.5.7.3.1") }, true));
            using var generated = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-10), DateTimeOffset.UtcNow.AddYears(2));
            var temp = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write, Share = FileShare.None };
                if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
                using (var stream = new FileStream(temp, options)) stream.Write(generated.Export(X509ContentType.Pfx));
                try { File.Move(temp, file); } catch (IOException) when (File.Exists(file)) { }
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }
        var cert = X509CertificateLoader.LoadPkcs12FromFile(file, null, OperatingSystem.IsWindows() ? X509KeyStorageFlags.UserKeySet : X509KeyStorageFlags.EphemeralKeySet);
        // Only this .cer file is meant for manual transfer. Never transfer the .pfx.
        var publicFile = Path.ChangeExtension(file, ".cer");
        if (!File.Exists(publicFile) || !File.ReadAllBytes(publicFile).AsSpan().SequenceEqual(cert.RawData))
            File.WriteAllBytes(publicFile, cert.RawData);
        var pairing = Json.Object(("url", address.GetLeftPart(UriPartial.Authority)),
            ("remoteUrl", remote?.GetLeftPart(UriPartial.Authority)), ("certificate", Convert.ToBase64String(cert.RawData)));
        File.WriteAllText(Path.Combine(configuration.DataDirectory, "codexlink-pairing.json"), Json.Compact(pairing));
        return new(address, remote, cert);
    }

    public void Dispose() => Certificate.Dispose();
}
