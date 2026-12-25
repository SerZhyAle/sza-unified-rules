#nullable enable
// CANONR-1019 (child 2/6 of CANONR-0943): canonical request signing and ECDSA P-256 verification against
// enrolled device public keys. Rejects untrusted, revoked, key-changed, and tampered envelopes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteSignedRequest
    {
        public RemoteCommandEnvelope Envelope { get; set; } = new RemoteCommandEnvelope();
        public string SignatureBase64 { get; set; } = "";
        public string KeyFingerprint { get; set; } = "";
        public string PublicKeySpkiBase64 { get; set; } = "";
    }

    public sealed class RemoteAuthResult
    {
        public bool Authenticated { get; set; }
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.SealedFailed;
        public bool SilentDrop { get; set; }
        public string WireErrorCode { get; set; } = "";
        public string Reason { get; set; } = "";
        public string DeviceId { get; set; } = "";
        public EnrolledDeviceRecord? Device { get; set; }
    }

    public static class RemoteRequestAuthenticator
    {
        public const string DomainTag = "pqshell-remote-v1";
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(false);

        /// <summary>
        /// Length-prefixed canonical UTF-8 representation of a command envelope so delimiter injection
        /// and field reordering cannot produce signature collisions.
        /// </summary>
        public static byte[] BuildCanonicalPayload(RemoteCommandEnvelope envelope)
        {
            if (envelope == null) throw new ArgumentNullException(nameof(envelope));
            using (var ms = new MemoryStream())
            {
                WriteField(ms, DomainTag);
                WriteField(ms, envelope.RequestId ?? "");
                WriteField(ms, envelope.ControllerDeviceId ?? "");
                WriteField(ms, RemoteCommandCatalog.NormalizeVerb(envelope.Verb));
                WriteField(ms, envelope.IssuedAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture));
                WriteField(ms, envelope.TtlSeconds.ToString(CultureInfo.InvariantCulture));

                Dictionary<string, string> args = envelope.Args ?? new Dictionary<string, string>();
                var keys = new List<string>(args.Keys);
                keys.Sort(StringComparer.Ordinal);
                WriteField(ms, keys.Count.ToString(CultureInfo.InvariantCulture));
                foreach (string key in keys)
                {
                    WriteField(ms, key);
                    WriteField(ms, args[key] ?? "");
                }

                RemoteDoubleConfirmation? dc = envelope.DoubleConfirmation;
                if (dc == null)
                {
                    WriteField(ms, "0");
                }
                else
                {
                    WriteField(ms, "1");
                    WriteField(ms, dc.FirstId ?? "");
                    WriteField(ms, dc.FirstAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture));
                    WriteField(ms, dc.SecondId ?? "");
                    WriteField(ms, dc.SecondAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture));
                    WriteField(ms, dc.TargetWorkerId ?? "");
                }

                return ms.ToArray();
            }
        }

        /// <summary>Signs a command envelope with an ECDSA P-256 private key (for clients and tests).</summary>
        public static RemoteSignedRequest SignEnvelope(
            RemoteCommandEnvelope envelope,
            ECDsa privateKey,
            bool includeKeyFingerprint = true,
            bool includePublicKey = false)
        {
            if (envelope == null) throw new ArgumentNullException(nameof(envelope));
            if (privateKey == null) throw new ArgumentNullException(nameof(privateKey));

            byte[] spki = privateKey.ExportSubjectPublicKeyInfo();
            byte[] canonical = BuildCanonicalPayload(envelope);
            byte[] signature = privateKey.SignData(canonical, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);

            return new RemoteSignedRequest
            {
                Envelope = envelope,
                SignatureBase64 = Convert.ToBase64String(signature),
                KeyFingerprint = includeKeyFingerprint ? RemoteTlsCertificateManager.ComputeSpkiFingerprint(spki) : "",
                PublicKeySpkiBase64 = includePublicKey ? Convert.ToBase64String(spki) : "",
            };
        }

        public static RemoteAuthResult Authenticate(RemoteBridgeConfig config, RemoteSignedRequest? signedRequest)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            if (signedRequest == null)
            {
                return RefuseSealed("signature-missing", "");
            }
            return Authenticate(
                config,
                signedRequest.Envelope,
                signedRequest.SignatureBase64,
                signedRequest.KeyFingerprint,
                signedRequest.PublicKeySpkiBase64);
        }

        public static RemoteAuthResult Authenticate(
            RemoteBridgeConfig config,
            RemoteCommandEnvelope? envelope,
            string? signatureBase64,
            string? presentedKeyFingerprint = null,
            string? presentedPublicKeySpkiBase64 = null)
        {
            if (config == null) throw new ArgumentNullException(nameof(config));
            if (envelope == null || string.IsNullOrWhiteSpace(envelope.ControllerDeviceId) || string.IsNullOrWhiteSpace(signatureBase64))
            {
                return RefuseSealed("signature-missing", envelope?.ControllerDeviceId ?? "");
            }

            string deviceId = envelope.ControllerDeviceId;
            EnrolledDeviceRecord? device = config.FindDevice(deviceId);
            if (device == null)
            {
                return RefuseNotPermitted("unknown-device", deviceId);
            }
            if (device.Revoked)
            {
                return RefuseNotPermitted("device-revoked", deviceId);
            }

            if (!RemotePairingService.TryValidateP256PublicKey(device.PublicKeySpkiBase64, out byte[] storedSpki, out string storedFingerprint))
            {
                return RefuseSealed("device-key-missing", deviceId);
            }
            if (!string.IsNullOrEmpty(device.KeyFingerprint) &&
                !RemotePairingService.FixedTimeEqualsAscii(storedFingerprint, device.KeyFingerprint.Trim().ToLowerInvariant()))
            {
                return RefuseSealed("key-changed", deviceId);
            }

            if (!string.IsNullOrWhiteSpace(presentedKeyFingerprint))
            {
                string cleanPresented = presentedKeyFingerprint!.Trim().ToLowerInvariant();
                if (!RemotePairingService.FixedTimeEqualsAscii(cleanPresented, storedFingerprint))
                {
                    return RefuseSealed("key-changed", deviceId);
                }
            }

            if (!string.IsNullOrWhiteSpace(presentedPublicKeySpkiBase64))
            {
                if (!RemotePairingService.TryValidateP256PublicKey(presentedPublicKeySpkiBase64, out byte[] _, out string presentedFp) ||
                    !RemotePairingService.FixedTimeEqualsAscii(presentedFp, storedFingerprint))
                {
                    return RefuseSealed("key-changed", deviceId);
                }
            }

            byte[] signatureBytes;
            try
            {
                signatureBytes = Convert.FromBase64String(signatureBase64!.Trim());
            }
            catch (FormatException)
            {
                return RefuseSealed("signature-invalid", deviceId);
            }
            if (signatureBytes.Length == 0)
            {
                return RefuseSealed("signature-invalid", deviceId);
            }

            byte[] canonical = BuildCanonicalPayload(envelope);
            bool valid;
            try
            {
                using (ECDsa verifier = ECDsa.Create())
                {
                    verifier.ImportSubjectPublicKeyInfo(storedSpki, out int _);
                    DSASignatureFormat format = signatureBytes.Length == 64
                        ? DSASignatureFormat.IeeeP1363FixedFieldConcatenation
                        : DSASignatureFormat.Rfc3279DerSequence;
                    valid = verifier.VerifyData(canonical, signatureBytes, HashAlgorithmName.SHA256, format);
                }
            }
            catch (CryptographicException)
            {
                valid = false;
            }

            if (!valid)
            {
                return RefuseSealed("signature-invalid", deviceId);
            }

            return new RemoteAuthResult
            {
                Authenticated = true,
                Outcome = RemoteOutcome.Done,
                SilentDrop = false,
                WireErrorCode = "",
                Reason = "authenticated",
                DeviceId = deviceId,
                Device = device.Clone(),
            };
        }

        private static void WriteField(MemoryStream ms, string value)
        {
            byte[] utf8 = Utf8NoBom.GetBytes(value);
            byte[] prefix = Encoding.ASCII.GetBytes(utf8.Length.ToString(CultureInfo.InvariantCulture) + ":");
            ms.Write(prefix, 0, prefix.Length);
            ms.Write(utf8, 0, utf8.Length);
            ms.WriteByte((byte)'\n');
        }

        private static RemoteAuthResult RefuseSealed(string reason, string deviceId)
        {
            return new RemoteAuthResult
            {
                Authenticated = false,
                Outcome = RemoteOutcome.SealedFailed,
                SilentDrop = true,
                WireErrorCode = "sealed-failed",
                Reason = reason,
                DeviceId = deviceId,
            };
        }

        private static RemoteAuthResult RefuseNotPermitted(string reason, string deviceId)
        {
            return new RemoteAuthResult
            {
                Authenticated = false,
                Outcome = RemoteOutcome.NotPermitted,
                SilentDrop = false,
                WireErrorCode = "not-permitted",
                Reason = reason,
                DeviceId = deviceId,
            };
        }
    }
}
