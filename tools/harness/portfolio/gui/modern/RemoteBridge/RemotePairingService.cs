#nullable enable
// CANONR-1019 (child 2/6 of CANONR-0943): short-lived single-use device pairing sessions with QR URI generation,
// default Read-only enrollment (safe -> always, all other -> no-access), key-change silent refusal, and immediate
// revocation raising DeviceRevoked for live stream teardown.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteDeviceRevokedEventArgs : EventArgs
    {
        public RemoteDeviceRevokedEventArgs(string deviceId, DateTimeOffset revokedAtUtc)
        {
            DeviceId = deviceId ?? "";
            RevokedAtUtc = revokedAtUtc;
        }

        public string DeviceId { get; }
        public DateTimeOffset RevokedAtUtc { get; }
    }

    public sealed class RemotePairingUriPayload
    {
        public string Host { get; set; } = "";
        public string LanAddress { get; set; } = "";
        public int Port { get; set; }
        public string CertSha256Fingerprint { get; set; } = "";
        public string SpkiSha256Fingerprint { get; set; } = "";
        public string Token { get; set; } = "";
        public DateTimeOffset ExpiresAtUtc { get; set; } = DateTimeOffset.MinValue;
    }

    public sealed class RemotePairingSession
    {
        public RemotePairingSession(
            string sessionId,
            string token,
            string pairingUri,
            QrCodeMatrix qrMatrix,
            string host,
            string lanAddress,
            int port,
            string certSha256Fingerprint,
            string spkiSha256Fingerprint,
            DateTimeOffset createdAtUtc,
            DateTimeOffset expiresAtUtc)
        {
            SessionId = sessionId;
            Token = token;
            PairingUri = pairingUri;
            QrMatrix = qrMatrix;
            Host = host;
            LanAddress = lanAddress;
            Port = port;
            CertSha256Fingerprint = certSha256Fingerprint;
            SpkiSha256Fingerprint = spkiSha256Fingerprint;
            CreatedAtUtc = createdAtUtc;
            ExpiresAtUtc = expiresAtUtc;
        }

        public string SessionId { get; }
        public string Token { get; }
        public string PairingUri { get; }
        public QrCodeMatrix QrMatrix { get; }
        public string Host { get; }
        public string LanAddress { get; }
        public int Port { get; }
        public string CertSha256Fingerprint { get; }
        public string SpkiSha256Fingerprint { get; }
        public DateTimeOffset CreatedAtUtc { get; }
        public DateTimeOffset ExpiresAtUtc { get; }
        public bool Consumed { get; internal set; }
        public bool Cancelled { get; internal set; }
    }

    public sealed class RemotePairingEnrollmentRequest
    {
        public string Token { get; set; } = "";
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        public string PublicKeySpkiBase64 { get; set; } = "";
    }

    public sealed class RemotePairingResult
    {
        public bool Succeeded { get; set; }
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.NotPermitted;
        public bool SilentDrop { get; set; }
        public string Reason { get; set; } = "";
        public EnrolledDeviceRecord? Device { get; set; }
    }

    public sealed class RemotePairingService
    {
        public const int DefaultTtlSeconds = 120;
        public const int MinTtlSeconds = 15;
        public const int MaxTtlSeconds = 600;
        public const string PairingUriScheme = "pqshell-pair";
        public const string PairingUriPrefix = "pqshell-pair://v1?";
        public const int TokenByteLength = 32;
        public const int MaxFailedAttemptsPerSession = 5;
        public const int MaxDeviceIdLength = 128;
        public const int MaxDeviceNameLength = 128;
        private const string NistP256Oid = "1.2.840.10045.3.1.7";

        private readonly object gate = new object();
        private readonly RemoteBridgeConfigStore configStore;
        private readonly Func<DateTimeOffset> clock;
        private RemotePairingSession? activeSession;
        private int failedAttempts;

        public RemotePairingService(RemoteBridgeConfigStore configStore, Func<DateTimeOffset>? clock = null)
        {
            this.configStore = configStore ?? throw new ArgumentNullException(nameof(configStore));
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public event EventHandler<RemoteDeviceRevokedEventArgs>? DeviceRevoked;

        public RemotePairingSession StartPairingSession(
            RemoteBridgeConfig config,
            RemoteTlsCertificateInfo certInfo,
            int ttlSeconds = DefaultTtlSeconds)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            if (certInfo == null) throw new ArgumentNullException(nameof(certInfo));
            return StartPairingSession(
                config.PublicHost,
                config.LanAddress,
                config.ListenPort,
                certInfo.CertSha256Fingerprint,
                certInfo.SpkiSha256Fingerprint,
                ttlSeconds);
        }

        public RemotePairingSession StartPairingSession(
            string? host,
            string? lanAddress,
            int port,
            string certSha256Fingerprint,
            string spkiSha256Fingerprint = "",
            int ttlSeconds = DefaultTtlSeconds)
        {
            if (!RemoteBridgeConfig.IsValidPort(port))
                throw new ArgumentOutOfRangeException(nameof(port), "Listen port must be in 1024..65535.");
            if (string.IsNullOrWhiteSpace(certSha256Fingerprint))
                throw new ArgumentException("certSha256Fingerprint is required", nameof(certSha256Fingerprint));

            int clampedTtl = Math.Clamp(ttlSeconds, MinTtlSeconds, MaxTtlSeconds);
            string cleanHost = (host ?? "").Trim();
            string cleanLan = (lanAddress ?? "").Trim();
            string cleanFp = certSha256Fingerprint.Trim().ToLowerInvariant();
            string cleanSpki = (spkiSha256Fingerprint ?? "").Trim().ToLowerInvariant();

            string token = CreateUrlSafeToken(TokenByteLength);
            DateTimeOffset now = clock();
            DateTimeOffset expiresAt = now.AddSeconds(clampedTtl);
            string uri = BuildPairingUri(cleanHost, cleanLan, port, cleanFp, cleanSpki, token, expiresAt);
            QrCodeMatrix qr = QrCodeMatrix.Encode(uri, QrErrorCorrectionLevel.Medium);

            var session = new RemotePairingSession(
                Guid.NewGuid().ToString("N"),
                token,
                uri,
                qr,
                cleanHost,
                cleanLan,
                port,
                cleanFp,
                cleanSpki,
                now,
                expiresAt);

            lock (gate)
            {
                activeSession = session;
                failedAttempts = 0;
            }
            return session;
        }

        public RemotePairingSession? GetActiveSession()
        {
            lock (gate)
            {
                if (activeSession == null || activeSession.Consumed || activeSession.Cancelled) return null;
                if (clock() > activeSession.ExpiresAtUtc) return null;
                return activeSession;
            }
        }

        public void CancelActiveSession()
        {
            lock (gate)
            {
                if (activeSession != null) activeSession.Cancelled = true;
            }
        }

        public RemotePairingResult CompletePairing(RemotePairingEnrollmentRequest request)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            lock (gate)
            {
                if (activeSession == null || activeSession.Cancelled)
                {
                    return Fail(RemoteOutcome.NotPermitted, false, "pairing-session-missing");
                }
                if (activeSession.Consumed)
                {
                    return Fail(RemoteOutcome.NotPermitted, false, "pairing-token-used");
                }
                if (clock() > activeSession.ExpiresAtUtc)
                {
                    return Fail(RemoteOutcome.Expired, false, "pairing-token-expired");
                }

                if (!FixedTimeEqualsUtf8(request.Token ?? "", activeSession.Token))
                {
                    failedAttempts++;
                    if (failedAttempts >= MaxFailedAttemptsPerSession)
                    {
                        activeSession.Cancelled = true;
                    }
                    return Fail(RemoteOutcome.NotPermitted, false, "pairing-token-invalid");
                }

                string deviceId = (request.DeviceId ?? "").Trim();
                if (!IsValidDeviceId(deviceId))
                {
                    return Fail(RemoteOutcome.BadArgument, false, "invalid-device-id");
                }

                if (!TryValidateP256PublicKey(request.PublicKeySpkiBase64, out byte[] spkiBytes, out string keyFingerprint))
                {
                    return Fail(RemoteOutcome.BadArgument, false, "invalid-public-key");
                }

                RemoteBridgeConfig config = configStore.Load().Config;
                EnrolledDeviceRecord? existing = config.FindDevice(deviceId);
                if (existing != null && !string.IsNullOrEmpty(existing.KeyFingerprint) &&
                    !FixedTimeEqualsAscii(existing.KeyFingerprint, keyFingerprint))
                {
                    // Silent key-change refusal: invalidate the session so it cannot be retried.
                    activeSession.Consumed = true;
                    return Fail(RemoteOutcome.SealedFailed, true, "key-changed");
                }

                activeSession.Consumed = true;

                string deviceName = CleanDeviceName(request.DeviceName, deviceId);
                bool personalLinked = config.AccessMode == RemoteAccessMode.Personal;
                bool preserveStoredGrants = existing != null && !existing.Revoked;
                var preservedVerbGrants = new Dictionary<string, RemoteGrantLevel>();
                if (preserveStoredGrants && existing!.VerbGrants != null)
                {
                    foreach (KeyValuePair<string, RemoteGrantLevel> pair in existing.VerbGrants)
                    {
                        preservedVerbGrants[pair.Key] = pair.Value;
                    }
                }
                // Enrollment while in personal mode sets the link mark (REMOTE-CONTROL 0.30 rule 37);
                // stored grants remain None on fresh enrollment or are preserved across a same-key re-link for strict mode.
                var record = new EnrolledDeviceRecord
                {
                    DeviceId = deviceId,
                    DeviceName = deviceName,
                    KeyFingerprint = keyFingerprint,
                    PublicKeySpkiBase64 = Convert.ToBase64String(spkiBytes),
                    EnrolledAtUtc = clock(),
                    Revoked = false,
                    RevokedAtUtc = null,
                    PersonalLinked = personalLinked,
                    ReadOnlyGrant = preserveStoredGrants ? existing!.ReadOnlyGrant : RemoteGrantLevel.None,
                    EverydayGrant = preserveStoredGrants ? existing!.EverydayGrant : RemoteGrantLevel.None,
                    HighRiskGrant = preserveStoredGrants ? existing!.HighRiskGrant : RemoteGrantLevel.None,
                    VerbGrants = preservedVerbGrants,
                };

                RemoteConfigChangeResult saved = configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, record);
                if (!saved.Applied)
                {
                    return Fail(RemoteOutcome.Refused, false, saved.Reason.Length > 0 ? saved.Reason : "save-refused");
                }

                return new RemotePairingResult
                {
                    Succeeded = true,
                    Outcome = RemoteOutcome.Done,
                    SilentDrop = false,
                    Reason = "enrolled",
                    Device = record.Clone(),
                };
            }
        }

        public bool RevokeDevice(string deviceId)
        {
            if (string.IsNullOrWhiteSpace(deviceId)) return false;
            string cleanId = deviceId.Trim();
            DateTimeOffset revokedAt;

            lock (gate)
            {
                RemoteBridgeConfig config = configStore.Load().Config;
                EnrolledDeviceRecord? existing = config.FindDevice(cleanId);
                if (existing == null) return false;

                revokedAt = clock();
                existing.Revoked = true;
                existing.RevokedAtUtc = revokedAt;
                existing.PersonalLinked = false;
                existing.ReadOnlyGrant = RemoteGrantLevel.None;
                existing.EverydayGrant = RemoteGrantLevel.None;
                existing.HighRiskGrant = RemoteGrantLevel.None;
                existing.VerbGrants.Clear();

                RemoteConfigChangeResult saved = configStore.TryUpdateDevice(RemoteChangeOrigin.LocalPerson, existing);
                if (!saved.Applied) return false;
            }

            // Raise outside the lock so subscribers (such as stream teardown) cannot deadlock.
            DeviceRevoked?.Invoke(this, new RemoteDeviceRevokedEventArgs(cleanId, revokedAt));
            return true;
        }

        public static bool TryParsePairingUri(string? uri, out RemotePairingUriPayload? payload)
        {
            payload = null;
            if (string.IsNullOrWhiteSpace(uri)) return false;
            string text = uri!.Trim();
            if (!text.StartsWith(PairingUriPrefix, StringComparison.Ordinal)) return false;

            string query = text.Substring(PairingUriPrefix.Length);
            if (query.Length == 0) return false;

            var parsed = new RemotePairingUriPayload();
            bool hasExp = false;
            foreach (string pair in query.Split('&'))
            {
                if (pair.Length == 0) continue;
                int eq = pair.IndexOf('=');
                if (eq <= 0) return false;
                string key = Uri.UnescapeDataString(pair.Substring(0, eq));
                string val = Uri.UnescapeDataString(pair.Substring(eq + 1));
                switch (key)
                {
                    case "host":
                        parsed.Host = val;
                        break;
                    case "lan":
                        parsed.LanAddress = val;
                        break;
                    case "port":
                        if (!int.TryParse(val, NumberStyles.None, CultureInfo.InvariantCulture, out int port) ||
                            !RemoteBridgeConfig.IsValidPort(port)) return false;
                        parsed.Port = port;
                        break;
                    case "fp":
                        parsed.CertSha256Fingerprint = val.ToLowerInvariant();
                        break;
                    case "spki":
                        parsed.SpkiSha256Fingerprint = val.ToLowerInvariant();
                        break;
                    case "token":
                        parsed.Token = val;
                        break;
                    case "exp":
                        if (!long.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out long unixSeconds))
                            return false;
                        parsed.ExpiresAtUtc = DateTimeOffset.FromUnixTimeSeconds(unixSeconds);
                        hasExp = true;
                        break;
                }
            }

            if (parsed.Port == 0 || parsed.CertSha256Fingerprint.Length == 0 || parsed.Token.Length == 0 || !hasExp)
            {
                return false;
            }

            payload = parsed;
            return true;
        }

        public static bool TryValidateP256PublicKey(string? spkiBase64, out byte[] spkiBytes, out string fingerprint)
        {
            spkiBytes = Array.Empty<byte>();
            fingerprint = "";
            if (string.IsNullOrWhiteSpace(spkiBase64)) return false;

            byte[] decoded;
            try
            {
                decoded = Convert.FromBase64String(spkiBase64!.Trim());
            }
            catch (FormatException)
            {
                return false;
            }
            if (decoded.Length == 0) return false;

            try
            {
                using (ECDsa ecdsa = ECDsa.Create())
                {
                    ecdsa.ImportSubjectPublicKeyInfo(decoded, out int bytesRead);
                    if (bytesRead != decoded.Length) return false;
                    if (ecdsa.KeySize != 256) return false;
                    ECParameters parameters = ecdsa.ExportParameters(false);
                    string? oid = parameters.Curve.Oid?.Value;
                    if (!string.Equals(oid, NistP256Oid, StringComparison.Ordinal)) return false;
                }
            }
            catch (CryptographicException)
            {
                return false;
            }
            catch (NotSupportedException)
            {
                return false;
            }

            spkiBytes = decoded;
            fingerprint = RemoteTlsCertificateManager.ComputeSpkiFingerprint(decoded);
            return true;
        }

        internal static bool FixedTimeEqualsAscii(string left, string right)
        {
            byte[] a = Encoding.ASCII.GetBytes(left);
            byte[] b = Encoding.ASCII.GetBytes(right);
            return CryptographicOperations.FixedTimeEquals(a, b);
        }

        private static bool FixedTimeEqualsUtf8(string left, string right)
        {
            byte[] a = Encoding.UTF8.GetBytes(left);
            byte[] b = Encoding.UTF8.GetBytes(right);
            return CryptographicOperations.FixedTimeEquals(a, b);
        }

        private static string CreateUrlSafeToken(int byteLength)
        {
            byte[] bytes = RandomNumberGenerator.GetBytes(byteLength);
            try
            {
                return Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        private static string BuildPairingUri(
            string host,
            string lanAddress,
            int port,
            string certFingerprint,
            string spkiFingerprint,
            string token,
            DateTimeOffset expiresAtUtc)
        {
            var parts = new List<string>(7);
            if (host.Length > 0) parts.Add("host=" + Uri.EscapeDataString(host));
            if (lanAddress.Length > 0) parts.Add("lan=" + Uri.EscapeDataString(lanAddress));
            parts.Add("port=" + port.ToString(CultureInfo.InvariantCulture));
            parts.Add("fp=" + Uri.EscapeDataString(certFingerprint));
            if (spkiFingerprint.Length > 0) parts.Add("spki=" + Uri.EscapeDataString(spkiFingerprint));
            parts.Add("token=" + Uri.EscapeDataString(token));
            parts.Add("exp=" + expiresAtUtc.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture));
            return PairingUriPrefix + string.Join("&", parts);
        }

        private static bool IsValidDeviceId(string deviceId)
        {
            if (deviceId.Length == 0 || deviceId.Length > MaxDeviceIdLength) return false;
            foreach (char c in deviceId)
            {
                bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                          c == '-' || c == '_' || c == '.' || c == ':';
                if (!ok) return false;
            }
            return true;
        }

        private static string CleanDeviceName(string? name, string fallback)
        {
            string trimmed = (name ?? "").Trim();
            if (trimmed.Length == 0) return fallback;
            var sb = new StringBuilder(Math.Min(trimmed.Length, MaxDeviceNameLength));
            foreach (char c in trimmed)
            {
                if (sb.Length >= MaxDeviceNameLength) break;
                if (!char.IsControl(c)) sb.Append(c);
            }
            string result = sb.ToString().Trim();
            return result.Length == 0 ? fallback : result;
        }

        private static RemotePairingResult Fail(RemoteOutcome outcome, bool silentDrop, string reason)
        {
            return new RemotePairingResult
            {
                Succeeded = false,
                Outcome = outcome,
                SilentDrop = silentDrop,
                Reason = reason,
            };
        }
    }
}
