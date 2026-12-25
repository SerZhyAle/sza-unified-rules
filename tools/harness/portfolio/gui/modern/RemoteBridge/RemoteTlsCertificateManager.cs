#nullable enable
// CANONR-1019 (child 2/6 of CANONR-0943): self-signed ECDSA P-256 TLS certificate manager with SANs,
// SHA-256 cert/SPKI fingerprints, and Windows DPAPI CurrentUser encrypted storage (zero plaintext keys,
// zero admin rights, zero third-party dependencies).
using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace PQShell.Modern.RemoteBridge
{
    /// <summary>Seam over OS secret protection; the default implementation uses Windows DPAPI CurrentUser.</summary>
    public interface IRemoteDataProtector
    {
        byte[] Protect(byte[] plaintext, byte[] entropy);
        byte[] Unprotect(byte[] ciphertext, byte[] entropy);
    }

    public sealed class DpapiCurrentUserProtector : IRemoteDataProtector
    {
        public byte[] Protect(byte[] plaintext, byte[] entropy)
        {
            return ProtectedData.Protect(plaintext, entropy, DataProtectionScope.CurrentUser);
        }

        public byte[] Unprotect(byte[] ciphertext, byte[] entropy)
        {
            return ProtectedData.Unprotect(ciphertext, entropy, DataProtectionScope.CurrentUser);
        }
    }

    /// <summary>Loaded server certificate along with its SHA-256 fingerprints, SANs, and rotation metadata.</summary>
    public sealed class RemoteTlsCertificateInfo : IDisposable
    {
        public RemoteTlsCertificateInfo(
            X509Certificate2 certificate,
            string certSha256Fingerprint,
            string spkiSha256Fingerprint,
            IReadOnlyList<string> dnsNames,
            IReadOnlyList<string> ipAddresses,
            bool rotated,
            string reason)
        {
            Certificate = certificate ?? throw new ArgumentNullException(nameof(certificate));
            CertSha256Fingerprint = certSha256Fingerprint ?? "";
            SpkiSha256Fingerprint = spkiSha256Fingerprint ?? "";
            DnsNames = dnsNames ?? Array.Empty<string>();
            IpAddresses = ipAddresses ?? Array.Empty<string>();
            NotBeforeUtc = new DateTimeOffset(certificate.NotBefore.ToUniversalTime(), TimeSpan.Zero);
            NotAfterUtc = new DateTimeOffset(certificate.NotAfter.ToUniversalTime(), TimeSpan.Zero);
            Rotated = rotated;
            Reason = reason ?? "";
        }

        public X509Certificate2 Certificate { get; }
        public string CertSha256Fingerprint { get; }
        public string SpkiSha256Fingerprint { get; }
        public IReadOnlyList<string> DnsNames { get; }
        public IReadOnlyList<string> IpAddresses { get; }
        public DateTimeOffset NotBeforeUtc { get; }
        public DateTimeOffset NotAfterUtc { get; }
        public bool Rotated { get; }
        public string Reason { get; }

        public void Dispose()
        {
            Certificate.Dispose();
        }
    }

    /// <summary>
    /// Manages the bridge's self-signed ECDSA P-256 server TLS certificate stored inside a DPAPI-encrypted
    /// PFX envelope at &lt;PortfolioRoot&gt;/remote-bridge-cert.pfx.dpapi. Rotates cleanly when SANs change,
    /// expiry nears, the stored blob cannot be decoded, or rotation is explicitly requested.
    /// </summary>
    public sealed class RemoteTlsCertificateManager
    {
        public const string FileName = "remote-bridge-cert.pfx.dpapi";
        public const int DefaultValidityDays = 825;
        public const int RotationRenewWindowDays = 30;
        public const string SanExtensionOid = "2.5.29.17";
        private const string ServerAuthEkuOid = "1.3.6.1.5.5.7.3.1";
        private const int EnvelopeMagicLength = 4;
        private static readonly byte[] EnvelopeMagic = new byte[] { (byte)'P', (byte)'Q', (byte)'B', (byte)'1' };
        private static readonly byte[] DpapiEntropy = Encoding.UTF8.GetBytes("PQShell.Modern.RemoteBridge.TlsCert.v1");

        private readonly object gate = new object();
        private readonly string path;
        private readonly Func<DateTimeOffset> clock;
        private readonly IRemoteDataProtector protector;
        private readonly int validityDays;

        public RemoteTlsCertificateManager(
            string portfolioRoot,
            Func<DateTimeOffset>? clock = null,
            IRemoteDataProtector? protector = null,
            int validityDays = DefaultValidityDays)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot))
                throw new ArgumentException("portfolioRoot is required", nameof(portfolioRoot));
            path = Path.Combine(portfolioRoot, FileName);
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.protector = protector ?? new DpapiCurrentUserProtector();
            this.validityDays = Math.Clamp(validityDays, 1, 3650);
        }

        public string FilePath { get { return path; } }

        public RemoteTlsCertificateInfo EnsureCertificate(RemoteBridgeConfig config, bool forceRotate = false)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            return EnsureCertificate(config.LanAddress, config.PublicHost, forceRotate);
        }

        public RemoteTlsCertificateInfo EnsureCertificate(string? lanAddress, string? publicHost, bool forceRotate = false)
        {
            BuildDesiredSans(lanAddress, publicHost, out string[] desiredDns, out IPAddress[] desiredIps);
            lock (gate)
            {
                if (forceRotate)
                {
                    return CreateAndPersist(desiredDns, desiredIps, "forced");
                }

                if (!File.Exists(path))
                {
                    return CreateAndPersist(desiredDns, desiredIps, "created");
                }

                X509Certificate2? existing = TryLoadCertificateUnlocked();
                if (existing == null)
                {
                    return CreateAndPersist(desiredDns, desiredIps, "corrupt-store");
                }

                string rotateReason = EvaluateRotationReason(existing, desiredDns, desiredIps, clock());
                if (rotateReason.Length == 0)
                {
                    return BuildInfo(existing, false, "existing-valid");
                }

                existing.Dispose();
                return CreateAndPersist(desiredDns, desiredIps, rotateReason);
            }
        }

        public RemoteTlsCertificateInfo Rotate(RemoteBridgeConfig config)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            return EnsureCertificate(config, true);
        }

        public RemoteTlsCertificateInfo? TryLoadCertificate()
        {
            lock (gate)
            {
                X509Certificate2? cert = TryLoadCertificateUnlocked();
                return cert == null ? null : BuildInfo(cert, false, "existing-valid");
            }
        }

        public static string ComputeCertFingerprint(X509Certificate2 certificate)
        {
            if (certificate == null) throw new ArgumentNullException(nameof(certificate));
            return Convert.ToHexStringLower(SHA256.HashData(certificate.RawData));
        }

        public static string ComputeSpkiFingerprint(X509Certificate2 certificate)
        {
            if (certificate == null) throw new ArgumentNullException(nameof(certificate));
            return ComputeSpkiFingerprint(certificate.PublicKey.ExportSubjectPublicKeyInfo());
        }

        public static string ComputeSpkiFingerprint(byte[] spkiDer)
        {
            if (spkiDer == null) throw new ArgumentNullException(nameof(spkiDer));
            return Convert.ToHexStringLower(SHA256.HashData(spkiDer));
        }

        public static void ExtractSans(X509Certificate2 certificate, out string[] dnsNames, out string[] ipAddresses)
        {
            if (certificate == null) throw new ArgumentNullException(nameof(certificate));
            var dnsSet = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);
            var ipSet = new SortedSet<string>(StringComparer.Ordinal);
            if (certificate.Extensions[SanExtensionOid] is X509SubjectAlternativeNameExtension san)
            {
                foreach (string dns in san.EnumerateDnsNames())
                {
                    if (!string.IsNullOrWhiteSpace(dns)) dnsSet.Add(dns.Trim().ToLowerInvariant());
                }
                foreach (IPAddress ip in san.EnumerateIPAddresses())
                {
                    ipSet.Add(ip.ToString());
                }
            }
            dnsNames = ToArray(dnsSet);
            ipAddresses = ToArray(ipSet);
        }

        public static void BuildDesiredSans(string? lanAddress, string? publicHost, out string[] dnsNames, out IPAddress[] ipAddresses)
        {
            var dnsSet = new SortedSet<string>(StringComparer.OrdinalIgnoreCase) { "localhost" };
            var ipMap = new SortedDictionary<string, IPAddress>(StringComparer.Ordinal)
            {
                [IPAddress.Loopback.ToString()] = IPAddress.Loopback,
                [IPAddress.IPv6Loopback.ToString()] = IPAddress.IPv6Loopback,
            };

            AddEndpointSan(lanAddress, dnsSet, ipMap);
            AddEndpointSan(publicHost, dnsSet, ipMap);

            dnsNames = ToArray(dnsSet);
            var ips = new IPAddress[ipMap.Count];
            ipMap.Values.CopyTo(ips, 0);
            ipAddresses = ips;
        }

        private static void AddEndpointSan(string? raw, SortedSet<string> dnsSet, SortedDictionary<string, IPAddress> ipMap)
        {
            if (string.IsNullOrWhiteSpace(raw)) return;
            string value = raw!.Trim();
            if (value.StartsWith("[", StringComparison.Ordinal) && value.EndsWith("]", StringComparison.Ordinal) && value.Length > 2)
            {
                value = value.Substring(1, value.Length - 2).Trim();
            }

            if (IPAddress.TryParse(value, out IPAddress? ip))
            {
                if (ip.Equals(IPAddress.Any) || ip.Equals(IPAddress.IPv6Any)) return;
                ipMap[ip.ToString()] = ip;
                return;
            }

            if (IsValidDnsName(value))
            {
                dnsSet.Add(value.ToLowerInvariant());
            }
        }

        private static bool IsValidDnsName(string value)
        {
            if (value.Length == 0 || value.Length > 253) return false;
            foreach (char c in value)
            {
                bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '-';
                if (!ok) return false;
            }
            return true;
        }

        private string EvaluateRotationReason(X509Certificate2 cert, string[] desiredDns, IPAddress[] desiredIps, DateTimeOffset now)
        {
            if (!cert.HasPrivateKey) return "corrupt-store";
            using (ECDsa? key = cert.GetECDsaPrivateKey())
            {
                if (key == null) return "corrupt-store";
            }

            DateTimeOffset notBefore = new DateTimeOffset(cert.NotBefore.ToUniversalTime(), TimeSpan.Zero);
            DateTimeOffset notAfter = new DateTimeOffset(cert.NotAfter.ToUniversalTime(), TimeSpan.Zero);
            if (notBefore > now.AddMinutes(10) || notAfter <= now.AddDays(RotationRenewWindowDays))
            {
                return "expired-or-expiring";
            }

            ExtractSans(cert, out string[] actualDns, out string[] actualIps);
            if (!SetsEqual(actualDns, desiredDns, StringComparer.OrdinalIgnoreCase))
            {
                return "san-changed";
            }

            var desiredIpStrings = new string[desiredIps.Length];
            for (int i = 0; i < desiredIps.Length; i++) desiredIpStrings[i] = desiredIps[i].ToString();
            if (!SetsEqual(actualIps, desiredIpStrings, StringComparer.Ordinal))
            {
                return "san-changed";
            }

            return "";
        }

        private RemoteTlsCertificateInfo CreateAndPersist(string[] desiredDns, IPAddress[] desiredIps, string reason)
        {
            DateTimeOffset now = clock();
            DateTimeOffset notBefore = now.AddMinutes(-5);
            DateTimeOffset notAfter = now.AddDays(validityDays);

            byte[]? pfxBytes = null;
            byte[]? pwBytes = null;
            byte[]? envelope = null;
            try
            {
                using (ECDsa ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256))
                {
                    var request = new CertificateRequest("CN=PQShell Remote Bridge", ecdsa, HashAlgorithmName.SHA256);
                    request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
                    request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
                    request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection { new Oid(ServerAuthEkuOid) }, false));

                    var sanBuilder = new SubjectAlternativeNameBuilder();
                    foreach (string dns in desiredDns) sanBuilder.AddDnsName(dns);
                    foreach (IPAddress ip in desiredIps) sanBuilder.AddIpAddress(ip);
                    request.CertificateExtensions.Add(sanBuilder.Build(false));
                    request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));

                    using (X509Certificate2 ephemeral = request.CreateSelfSigned(notBefore, notAfter))
                    {
                        string password = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32));
                        pfxBytes = ephemeral.Export(X509ContentType.Pfx, password);
                        pwBytes = Encoding.UTF8.GetBytes(password);

                        envelope = PackEnvelope(pwBytes, pfxBytes);
                        byte[] protectedBytes = protector.Protect(envelope, DpapiEntropy);
                        RemoteFileIo.WriteAllBytesAtomic(path, protectedBytes);

                        X509Certificate2 loaded = X509CertificateLoader.LoadPkcs12(pfxBytes, password, X509KeyStorageFlags.UserKeySet);
                        return BuildInfo(loaded, true, reason);
                    }
                }
            }
            finally
            {
                if (pfxBytes != null) CryptographicOperations.ZeroMemory(pfxBytes);
                if (pwBytes != null) CryptographicOperations.ZeroMemory(pwBytes);
                if (envelope != null) CryptographicOperations.ZeroMemory(envelope);
            }
        }

        private X509Certificate2? TryLoadCertificateUnlocked()
        {
            byte[]? protectedBytes = null;
            byte[]? envelope = null;
            byte[]? pwBytes = null;
            byte[]? pfxBytes = null;
            try
            {
                protectedBytes = RemoteFileIo.ReadAllBytesShared(path);
                if (protectedBytes.Length == 0) return null;

                envelope = protector.Unprotect(protectedBytes, DpapiEntropy);
                if (!TryUnpackEnvelope(envelope, out pwBytes, out pfxBytes)) return null;

                string password = Encoding.UTF8.GetString(pwBytes);
                X509Certificate2 cert = X509CertificateLoader.LoadPkcs12(pfxBytes, password, X509KeyStorageFlags.UserKeySet);
                if (!cert.HasPrivateKey)
                {
                    cert.Dispose();
                    return null;
                }
                return cert;
            }
            catch (CryptographicException)
            {
                return null;
            }
            catch (IOException)
            {
                return null;
            }
            catch (UnauthorizedAccessException)
            {
                return null;
            }
            catch (FormatException)
            {
                return null;
            }
            finally
            {
                if (envelope != null) CryptographicOperations.ZeroMemory(envelope);
                if (pwBytes != null) CryptographicOperations.ZeroMemory(pwBytes);
                if (pfxBytes != null) CryptographicOperations.ZeroMemory(pfxBytes);
            }
        }

        private static byte[] PackEnvelope(byte[] passwordUtf8, byte[] pfxBytes)
        {
            if (passwordUtf8.Length > ushort.MaxValue)
                throw new ArgumentException("PFX password exceeds envelope limit", nameof(passwordUtf8));
            var result = new byte[EnvelopeMagicLength + 2 + passwordUtf8.Length + pfxBytes.Length];
            Buffer.BlockCopy(EnvelopeMagic, 0, result, 0, EnvelopeMagicLength);
            BinaryPrimitives.WriteUInt16BigEndian(result.AsSpan(EnvelopeMagicLength, 2), (ushort)passwordUtf8.Length);
            Buffer.BlockCopy(passwordUtf8, 0, result, EnvelopeMagicLength + 2, passwordUtf8.Length);
            Buffer.BlockCopy(pfxBytes, 0, result, EnvelopeMagicLength + 2 + passwordUtf8.Length, pfxBytes.Length);
            return result;
        }

        private static bool TryUnpackEnvelope(byte[] envelope, out byte[] passwordUtf8, out byte[] pfxBytes)
        {
            passwordUtf8 = Array.Empty<byte>();
            pfxBytes = Array.Empty<byte>();
            if (envelope.Length < EnvelopeMagicLength + 2) return false;
            for (int i = 0; i < EnvelopeMagicLength; i++)
            {
                if (envelope[i] != EnvelopeMagic[i]) return false;
            }
            int pwLen = BinaryPrimitives.ReadUInt16BigEndian(envelope.AsSpan(EnvelopeMagicLength, 2));
            int pfxOffset = EnvelopeMagicLength + 2 + pwLen;
            if (pwLen == 0 || pfxOffset >= envelope.Length) return false;
            passwordUtf8 = new byte[pwLen];
            pfxBytes = new byte[envelope.Length - pfxOffset];
            Buffer.BlockCopy(envelope, EnvelopeMagicLength + 2, passwordUtf8, 0, pwLen);
            Buffer.BlockCopy(envelope, pfxOffset, pfxBytes, 0, pfxBytes.Length);
            return true;
        }

        private static RemoteTlsCertificateInfo BuildInfo(X509Certificate2 cert, bool rotated, string reason)
        {
            ExtractSans(cert, out string[] dnsNames, out string[] ipAddresses);
            return new RemoteTlsCertificateInfo(
                cert,
                ComputeCertFingerprint(cert),
                ComputeSpkiFingerprint(cert),
                dnsNames,
                ipAddresses,
                rotated,
                reason);
        }

        private static bool SetsEqual(string[] left, string[] right, StringComparer comparer)
        {
            if (left.Length != right.Length) return false;
            var set = new HashSet<string>(left, comparer);
            foreach (string item in right)
            {
                if (!set.Contains(item)) return false;
            }
            return true;
        }

        private static string[] ToArray(SortedSet<string> set)
        {
            var array = new string[set.Count];
            set.CopyTo(array);
            return array;
        }
    }
}
