#nullable enable
// CANONR-1019 (child 2/6 of CANONR-0943): pure C# ISO/IEC 18004 Model 2 QR code encoder (byte mode with
// Reed-Solomon error correction, Versions 1..20, zero external dependencies).
using System;
using System.Collections.Generic;
using System.Text;

namespace PQShell.Modern.RemoteBridge
{
    public enum QrErrorCorrectionLevel
    {
        Low = 0,
        Medium = 1,
        Quartile = 2,
        High = 3,
    }

    /// <summary>Immutable QR code module matrix with quiet-zone helpers and ASCII rendering.</summary>
    public sealed class QrCodeMatrix
    {
        public const int DefaultQuietZone = 4;
        public const int MinVersion = 1;
        public const int MaxVersion = 20;

        private const int FormatPolynomial = 0x537;
        private const int FormatMask = 0x5412;
        private const int VersionPolynomial = 0x1F25;
        private const int PenaltyN1 = 3;
        private const int PenaltyN2 = 3;
        private const int PenaltyN3 = 40;
        private const int PenaltyN4 = 10;

        // Format indicator bits per ISO/IEC 18004 Table 12 (indexed by QrErrorCorrectionLevel).
        private static readonly int[] EccFormatBits = new int[] { 1, 0, 3, 2 };

        // ECC codewords per block, ISO/IEC 18004 Table 9, Versions 1..20.
        private static readonly byte[][] EccCodewordsPerBlock = new byte[][]
        {
            // Low
            new byte[] { 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28 },
            // Medium
            new byte[] { 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26 },
            // Quartile
            new byte[] { 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30 },
            // High
            new byte[] { 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28 },
        };

        // Number of error correction blocks, ISO/IEC 18004 Table 9, Versions 1..20.
        private static readonly byte[][] NumErrorCorrectionBlocks = new byte[][]
        {
            // Low
            new byte[] { 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8 },
            // Medium
            new byte[] { 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16 },
            // Quartile
            new byte[] { 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20 },
            // High
            new byte[] { 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25 },
        };

        private readonly bool[,] modules;

        private QrCodeMatrix(int version, QrErrorCorrectionLevel ecc, int maskPattern, int quietZone, bool[,] modules)
        {
            Version = version;
            Size = 17 + 4 * version;
            QuietZone = quietZone;
            TotalSize = Size + 2 * quietZone;
            ErrorCorrectionLevel = ecc;
            MaskPattern = maskPattern;
            this.modules = modules;
        }

        public int Version { get; }
        public int Size { get; }
        public int QuietZone { get; }
        public int TotalSize { get; }
        public QrErrorCorrectionLevel ErrorCorrectionLevel { get; }
        public int MaskPattern { get; }

        public bool GetModule(int row, int col)
        {
            if (row < 0 || row >= Size) throw new ArgumentOutOfRangeException(nameof(row));
            if (col < 0 || col >= Size) throw new ArgumentOutOfRangeException(nameof(col));
            return modules[row, col];
        }

        public bool GetModuleWithQuietZone(int row, int col)
        {
            if (row < 0 || row >= TotalSize) throw new ArgumentOutOfRangeException(nameof(row));
            if (col < 0 || col >= TotalSize) throw new ArgumentOutOfRangeException(nameof(col));
            int innerRow = row - QuietZone;
            int innerCol = col - QuietZone;
            if (innerRow < 0 || innerRow >= Size || innerCol < 0 || innerCol >= Size) return false;
            return modules[innerRow, innerCol];
        }

        public bool[,] ToBoolGrid(bool includeQuietZone = true)
        {
            int dim = includeQuietZone ? TotalSize : Size;
            var grid = new bool[dim, dim];
            for (int r = 0; r < dim; r++)
            {
                for (int c = 0; c < dim; c++)
                {
                    grid[r, c] = includeQuietZone ? GetModuleWithQuietZone(r, c) : modules[r, c];
                }
            }
            return grid;
        }

        public string ToAscii(bool includeQuietZone = true)
        {
            int dim = includeQuietZone ? TotalSize : Size;
            var sb = new StringBuilder(dim * (dim * 2 + 1));
            for (int r = 0; r < dim; r++)
            {
                for (int c = 0; c < dim; c++)
                {
                    bool dark = includeQuietZone ? GetModuleWithQuietZone(r, c) : modules[r, c];
                    sb.Append(dark ? "##" : "  ");
                }
                sb.Append('\n');
            }
            return sb.ToString();
        }

        public static QrCodeMatrix Encode(string text, QrErrorCorrectionLevel ecc = QrErrorCorrectionLevel.Medium, int quietZone = DefaultQuietZone)
        {
            if (text == null) throw new ArgumentNullException(nameof(text));
            return EncodeBytes(Encoding.UTF8.GetBytes(text), ecc, quietZone);
        }

        public static QrCodeMatrix EncodeBytes(byte[] data, QrErrorCorrectionLevel ecc = QrErrorCorrectionLevel.Medium, int quietZone = DefaultQuietZone)
        {
            if (data == null) throw new ArgumentNullException(nameof(data));
            if (quietZone < 0) throw new ArgumentOutOfRangeException(nameof(quietZone));
            int eccIdx = (int)ecc;
            if (eccIdx < 0 || eccIdx > 3) throw new ArgumentOutOfRangeException(nameof(ecc));

            int version = SelectVersion(data.Length, eccIdx);
            int dataCapacityBytes = GetDataCodewords(version, eccIdx);
            byte[] dataCodewords = BuildByteModeCodewords(data, version, dataCapacityBytes);
            byte[] finalCodewords = AddEccAndInterleave(dataCodewords, version, eccIdx);

            int size = 17 + 4 * version;
            var isFunction = new bool[size, size];
            var baseModules = new bool[size, size];

            DrawFunctionPatterns(baseModules, isFunction, version, size);
            DrawCodewords(baseModules, isFunction, finalCodewords, size);

            int bestMask = 0;
            int minPenalty = int.MaxValue;
            bool[,]? bestModules = null;

            for (int mask = 0; mask < 8; mask++)
            {
                var candidate = (bool[,])baseModules.Clone();
                ApplyMask(candidate, isFunction, mask, size);
                DrawFormatBits(candidate, isFunction, eccIdx, mask, size);
                int penalty = GetPenaltyScore(candidate, size);
                if (penalty < minPenalty)
                {
                    minPenalty = penalty;
                    bestMask = mask;
                    bestModules = candidate;
                }
            }

            return new QrCodeMatrix(version, ecc, bestMask, quietZone, bestModules!);
        }

        private static int SelectVersion(int byteCount, int eccIdx)
        {
            for (int version = MinVersion; version <= MaxVersion; version++)
            {
                int headerBits = 4 + (version <= 9 ? 8 : 16);
                int capacityBits = GetDataCodewords(version, eccIdx) * 8;
                if (headerBits + byteCount * 8 <= capacityBits)
                {
                    return version;
                }
            }
            throw new ArgumentException("Payload exceeds QR Version " + MaxVersion + " byte-mode capacity.", nameof(byteCount));
        }

        private static int GetNumRawDataModules(int version)
        {
            int result = (16 * version + 128) * version + 64;
            if (version >= 2)
            {
                int numAlign = version / 7 + 2;
                result -= (25 * numAlign - 10) * numAlign - 55;
                if (version >= 7) result -= 36;
            }
            return result;
        }

        private static int GetDataCodewords(int version, int eccIdx)
        {
            int totalCodewords = GetNumRawDataModules(version) / 8;
            int eccTotal = EccCodewordsPerBlock[eccIdx][version - 1] * NumErrorCorrectionBlocks[eccIdx][version - 1];
            return totalCodewords - eccTotal;
        }

        private static byte[] BuildByteModeCodewords(byte[] data, int version, int dataCapacityBytes)
        {
            var bits = new List<bool>(dataCapacityBytes * 8);
            AppendBits(bits, 0x4, 4); // Byte mode indicator.
            int countBits = version <= 9 ? 8 : 16;
            AppendBits(bits, data.Length, countBits);
            for (int i = 0; i < data.Length; i++)
            {
                AppendBits(bits, data[i], 8);
            }

            int capacityBits = dataCapacityBytes * 8;
            int terminatorBits = Math.Min(4, capacityBits - bits.Count);
            AppendBits(bits, 0, terminatorBits);
            while (bits.Count % 8 != 0) bits.Add(false);

            var codewords = new byte[dataCapacityBytes];
            int byteCount = bits.Count / 8;
            for (int i = 0; i < byteCount; i++)
            {
                int value = 0;
                for (int b = 0; b < 8; b++)
                {
                    value = (value << 1) | (bits[i * 8 + b] ? 1 : 0);
                }
                codewords[i] = (byte)value;
            }

            for (int i = byteCount; i < dataCapacityBytes; i++)
            {
                codewords[i] = ((i - byteCount) & 1) == 0 ? (byte)0xEC : (byte)0x11;
            }
            return codewords;
        }

        private static void AppendBits(List<bool> bits, int value, int length)
        {
            for (int i = length - 1; i >= 0; i--)
            {
                bits.Add(((value >> i) & 1) != 0);
            }
        }

        private static byte[] AddEccAndInterleave(byte[] data, int version, int eccIdx)
        {
            int numBlocks = NumErrorCorrectionBlocks[eccIdx][version - 1];
            int blockEccLen = EccCodewordsPerBlock[eccIdx][version - 1];
            int rawCodewords = GetNumRawDataModules(version) / 8;
            int numShortBlocks = numBlocks - (rawCodewords % numBlocks);
            int shortBlockLen = rawCodewords / numBlocks;
            int shortDataLen = shortBlockLen - blockEccLen;

            var blocks = new byte[numBlocks][];
            byte[] divisor = RsComputeDivisor(blockEccLen);

            int offset = 0;
            for (int i = 0; i < numBlocks; i++)
            {
                int datLen = shortDataLen + (i < numShortBlocks ? 0 : 1);
                var block = new byte[datLen + blockEccLen];
                Buffer.BlockCopy(data, offset, block, 0, datLen);
                offset += datLen;

                byte[] ecc = RsComputeRemainder(block, datLen, divisor);
                Buffer.BlockCopy(ecc, 0, block, datLen, blockEccLen);
                blocks[i] = block;
            }

            var result = new byte[rawCodewords];
            int pos = 0;
            int maxDataLen = shortDataLen + (numShortBlocks < numBlocks ? 1 : 0);
            for (int col = 0; col < maxDataLen; col++)
            {
                for (int b = 0; b < numBlocks; b++)
                {
                    if (col == shortDataLen && b < numShortBlocks) continue;
                    result[pos++] = blocks[b][col];
                }
            }
            for (int col = 0; col < blockEccLen; col++)
            {
                for (int b = 0; b < numBlocks; b++)
                {
                    int eccOffset = shortDataLen + (b < numShortBlocks ? 0 : 1) + col;
                    result[pos++] = blocks[b][eccOffset];
                }
            }
            return result;
        }

        private static byte[] RsComputeDivisor(int degree)
        {
            var result = new byte[degree];
            result[degree - 1] = 1;
            int root = 1;
            for (int i = 0; i < degree; i++)
            {
                for (int j = 0; j < degree; j++)
                {
                    result[j] = RsMultiply(result[j], (byte)root);
                    if (j + 1 < degree) result[j] ^= result[j + 1];
                }
                root = RsMultiply((byte)root, 0x02);
            }
            return result;
        }

        private static byte[] RsComputeRemainder(byte[] data, int dataLength, byte[] divisor)
        {
            var result = new byte[divisor.Length];
            for (int i = 0; i < dataLength; i++)
            {
                byte factor = (byte)(data[i] ^ result[0]);
                Array.Copy(result, 1, result, 0, result.Length - 1);
                result[result.Length - 1] = 0;
                for (int j = 0; j < divisor.Length; j++)
                {
                    result[j] ^= RsMultiply(divisor[j], factor);
                }
            }
            return result;
        }

        private static byte RsMultiply(byte x, byte y)
        {
            int z = 0;
            for (int i = 7; i >= 0; i--)
            {
                z = (z << 1) ^ ((z >> 7) * 0x11D);
                z ^= ((y >> i) & 1) * x;
            }
            return (byte)z;
        }

        private static void SetFunctionModule(bool[,] modules, bool[,] isFunction, int row, int col, bool isDark)
        {
            modules[row, col] = isDark;
            isFunction[row, col] = true;
        }

        private static void DrawFunctionPatterns(bool[,] modules, bool[,] isFunction, int version, int size)
        {
            // Timing patterns on row 6 and column 6.
            for (int i = 0; i < size; i++)
            {
                SetFunctionModule(modules, isFunction, 6, i, (i & 1) == 0);
                SetFunctionModule(modules, isFunction, i, 6, (i & 1) == 0);
            }

            // Three finder patterns plus their light separators.
            DrawFinderPattern(modules, isFunction, 3, 3, size);
            DrawFinderPattern(modules, isFunction, 3, size - 4, size);
            DrawFinderPattern(modules, isFunction, size - 4, 3, size);

            // Alignment patterns.
            int[] alignPos = GetAlignmentPatternPositions(version, size);
            int numAlign = alignPos.Length;
            for (int i = 0; i < numAlign; i++)
            {
                for (int j = 0; j < numAlign; j++)
                {
                    bool isCorner = (i == 0 && j == 0) || (i == 0 && j == numAlign - 1) || (i == numAlign - 1 && j == 0);
                    if (!isCorner)
                    {
                        DrawAlignmentPattern(modules, isFunction, alignPos[i], alignPos[j]);
                    }
                }
            }

            // Dark module mandated by ISO/IEC 18004 section 7.9.
            SetFunctionModule(modules, isFunction, 4 * version + 9, 8, true);

            // Reserve format information bits (filled per mask during mask scoring).
            ReserveFormatBits(modules, isFunction, size);

            // Version information bits (Versions 7..20).
            if (version >= 7)
            {
                DrawVersionBits(modules, isFunction, version, size);
            }
        }

        private static void DrawFinderPattern(bool[,] modules, bool[,] isFunction, int centerRow, int centerCol, int size)
        {
            for (int dr = -4; dr <= 4; dr++)
            {
                for (int dc = -4; dc <= 4; dc++)
                {
                    int r = centerRow + dr;
                    int c = centerCol + dc;
                    if (r < 0 || r >= size || c < 0 || c >= size) continue;
                    int dist = Math.Max(Math.Abs(dr), Math.Abs(dc));
                    bool dark = dist != 2 && dist != 4;
                    SetFunctionModule(modules, isFunction, r, c, dark);
                }
            }
        }

        private static void DrawAlignmentPattern(bool[,] modules, bool[,] isFunction, int centerRow, int centerCol)
        {
            for (int dr = -2; dr <= 2; dr++)
            {
                for (int dc = -2; dc <= 2; dc++)
                {
                    int dist = Math.Max(Math.Abs(dr), Math.Abs(dc));
                    SetFunctionModule(modules, isFunction, centerRow + dr, centerCol + dc, dist != 1);
                }
            }
        }

        private static int[] GetAlignmentPatternPositions(int version, int size)
        {
            if (version == 1) return Array.Empty<int>();
            int numAlign = version / 7 + 2;
            int step = ((version * 4 + numAlign * 2 + 1) / (numAlign * 2 - 2)) * 2;
            var result = new int[numAlign];
            result[0] = 6;
            for (int i = numAlign - 1, pos = size - 7; i >= 1; i--, pos -= step)
            {
                result[i] = pos;
            }
            return result;
        }

        private static void ReserveFormatBits(bool[,] modules, bool[,] isFunction, int size)
        {
            for (int i = 0; i <= 5; i++) SetFunctionModule(modules, isFunction, 8, i, false);
            SetFunctionModule(modules, isFunction, 8, 7, false);
            SetFunctionModule(modules, isFunction, 8, 8, false);
            SetFunctionModule(modules, isFunction, 7, 8, false);
            for (int i = 9; i < 15; i++) SetFunctionModule(modules, isFunction, 14 - i, 8, false);

            for (int i = 0; i < 7; i++) SetFunctionModule(modules, isFunction, size - 1 - i, 8, false);
            for (int i = 7; i < 15; i++) SetFunctionModule(modules, isFunction, 8, size - 15 + i, false);
        }

        private static void DrawFormatBits(bool[,] modules, bool[,] isFunction, int eccIdx, int mask, int size)
        {
            int data = (EccFormatBits[eccIdx] << 3) | mask;
            int rem = data;
            for (int i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * FormatPolynomial);
            int bits = ((data << 10) | rem) ^ FormatMask;

            // Top-left copy (MSB bit 14 at (8, 0) through LSB bit 0 at (0, 8)).
            for (int i = 0; i <= 5; i++) SetFunctionModule(modules, isFunction, 8, i, ((bits >> (14 - i)) & 1) != 0);
            SetFunctionModule(modules, isFunction, 8, 7, ((bits >> 8) & 1) != 0);
            SetFunctionModule(modules, isFunction, 8, 8, ((bits >> 7) & 1) != 0);
            SetFunctionModule(modules, isFunction, 7, 8, ((bits >> 6) & 1) != 0);
            for (int i = 9; i < 15; i++) SetFunctionModule(modules, isFunction, 14 - i, 8, ((bits >> (14 - i)) & 1) != 0);

            // Second copy (bottom-left vertical MSB..bit8, top-right horizontal bit7..LSB).
            for (int i = 0; i < 7; i++) SetFunctionModule(modules, isFunction, size - 1 - i, 8, ((bits >> (14 - i)) & 1) != 0);
            for (int i = 7; i < 15; i++) SetFunctionModule(modules, isFunction, 8, size - 15 + i, ((bits >> (14 - i)) & 1) != 0);
        }

        private static void DrawVersionBits(bool[,] modules, bool[,] isFunction, int version, int size)
        {
            int rem = version;
            for (int i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * VersionPolynomial);
            int bits = (version << 12) | rem;
            for (int i = 0; i < 18; i++)
            {
                bool bit = ((bits >> i) & 1) != 0;
                int a = size - 11 + (i % 3);
                int b = i / 3;
                SetFunctionModule(modules, isFunction, a, b, bit);
                SetFunctionModule(modules, isFunction, b, a, bit);
            }
        }

        private static void DrawCodewords(bool[,] modules, bool[,] isFunction, byte[] codewords, int size)
        {
            int bitIndex = 0;
            int totalBits = codewords.Length * 8;
            for (int right = size - 1; right >= 1; right -= 2)
            {
                if (right == 6) right = 5;
                for (int vert = 0; vert < size; vert++)
                {
                    bool upward = ((right + 1) & 2) == 0;
                    int row = upward ? size - 1 - vert : vert;
                    for (int j = 0; j < 2; j++)
                    {
                        int col = right - j;
                        if (!isFunction[row, col] && bitIndex < totalBits)
                        {
                            bool dark = ((codewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1) != 0;
                            modules[row, col] = dark;
                            bitIndex++;
                        }
                    }
                }
            }
        }

        private static void ApplyMask(bool[,] modules, bool[,] isFunction, int mask, int size)
        {
            for (int r = 0; r < size; r++)
            {
                for (int c = 0; c < size; c++)
                {
                    if (isFunction[r, c]) continue;
                    bool invert;
                    switch (mask)
                    {
                        case 0: invert = (r + c) % 2 == 0; break;
                        case 1: invert = r % 2 == 0; break;
                        case 2: invert = c % 3 == 0; break;
                        case 3: invert = (r + c) % 3 == 0; break;
                        case 4: invert = (c / 3 + r / 2) % 2 == 0; break;
                        case 5: invert = (r * c) % 2 + (r * c) % 3 == 0; break;
                        case 6: invert = ((r * c) % 2 + (r * c) % 3) % 2 == 0; break;
                        case 7: invert = ((r + c) % 2 + (r * c) % 3) % 2 == 0; break;
                        default: throw new ArgumentOutOfRangeException(nameof(mask));
                    }
                    if (invert) modules[r, c] = !modules[r, c];
                }
            }
        }

        private static int GetPenaltyScore(bool[,] modules, int size)
        {
            int result = 0;

            // Rule N1: adjacent same-color modules in rows.
            for (int r = 0; r < size; r++)
            {
                bool runColor = false;
                int runLen = 0;
                for (int c = 0; c < size; c++)
                {
                    if (modules[r, c] == runColor)
                    {
                        runLen++;
                        if (runLen == 5) result += PenaltyN1;
                        else if (runLen > 5) result++;
                    }
                    else
                    {
                        runColor = modules[r, c];
                        runLen = 1;
                    }
                }
            }

            // Rule N1: adjacent same-color modules in columns.
            for (int c = 0; c < size; c++)
            {
                bool runColor = false;
                int runLen = 0;
                for (int r = 0; r < size; r++)
                {
                    if (modules[r, c] == runColor)
                    {
                        runLen++;
                        if (runLen == 5) result += PenaltyN1;
                        else if (runLen > 5) result++;
                    }
                    else
                    {
                        runColor = modules[r, c];
                        runLen = 1;
                    }
                }
            }

            // Rule N2: 2x2 blocks of the same color.
            for (int r = 0; r < size - 1; r++)
            {
                for (int c = 0; c < size - 1; c++)
                {
                    bool color = modules[r, c];
                    if (color == modules[r, c + 1] && color == modules[r + 1, c] && color == modules[r + 1, c + 1])
                    {
                        result += PenaltyN2;
                    }
                }
            }

            // Rule N3: finder-like 1:1:3:1:1 patterns preceded or followed by 4 light modules.
            for (int r = 0; r < size; r++)
            {
                for (int c = 0; c <= size - 11; c++)
                {
                    if (IsFinderLikeRow(modules, r, c)) result += PenaltyN3;
                }
            }
            for (int c = 0; c < size; c++)
            {
                for (int r = 0; r <= size - 11; r++)
                {
                    if (IsFinderLikeCol(modules, r, c)) result += PenaltyN3;
                }
            }

            // Rule N4: balance of dark vs light modules.
            int darkCount = 0;
            for (int r = 0; r < size; r++)
            {
                for (int c = 0; c < size; c++)
                {
                    if (modules[r, c]) darkCount++;
                }
            }
            int total = size * size;
            int k = (Math.Abs(darkCount * 20 - total * 10) + total - 1) / total - 1;
            if (k > 0) result += k * PenaltyN4;

            return result;
        }

        private static bool IsFinderLikeRow(bool[,] m, int r, int c)
        {
            bool a = m[r, c] && !m[r, c + 1] && m[r, c + 2] && m[r, c + 3] && m[r, c + 4] && !m[r, c + 5] && m[r, c + 6]
                && !m[r, c + 7] && !m[r, c + 8] && !m[r, c + 9] && !m[r, c + 10];
            bool b = !m[r, c] && !m[r, c + 1] && !m[r, c + 2] && !m[r, c + 3]
                && m[r, c + 4] && !m[r, c + 5] && m[r, c + 6] && m[r, c + 7] && m[r, c + 8] && !m[r, c + 9] && m[r, c + 10];
            return a || b;
        }

        private static bool IsFinderLikeCol(bool[,] m, int r, int c)
        {
            bool a = m[r, c] && !m[r + 1, c] && m[r + 2, c] && m[r + 3, c] && m[r + 4, c] && !m[r + 5, c] && m[r + 6, c]
                && !m[r + 7, c] && !m[r + 8, c] && !m[r + 9, c] && !m[r + 10, c];
            bool b = !m[r, c] && !m[r + 1, c] && !m[r + 2, c] && !m[r + 3, c]
                && m[r + 4, c] && !m[r + 5, c] && m[r + 6, c] && m[r + 7, c] && m[r + 8, c] && !m[r + 9, c] && m[r + 10, c];
            return a || b;
        }
    }
}
