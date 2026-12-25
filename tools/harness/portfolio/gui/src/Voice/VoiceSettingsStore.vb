Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization

''' <summary>
''' Thread-safe local persistence for PQShell voice capture settings stored outside repositories
''' under PortfolioState.PortfolioRoot\voice-settings.json via FileDoCli atomic writes with
''' non-locking shared-read fallback and corrupt-JSON safe fallback. Also manages %TEMP%\pq_voice\
''' recording paths, keeping completed recordings intact and removing cancelled captures only.
''' </summary>
Public NotInheritable Class VoiceSettingsStore
    Public Const FileName As String = "voice-settings.json"
    Public Const CurrentSchemaVersion As Integer = 1
    Public Const DefaultHotkeySpec As String = "Ctrl+Shift+V"
    Public Const RecordingFolderName As String = "pq_voice"

    Private Shared ReadOnly StoreLock As New Object()
    Private Shared ReadOnly JsonOptions As JsonSerializerOptions = CreateJsonOptions()

    Private Sub New()
    End Sub

    Private Shared Function CreateJsonOptions() As JsonSerializerOptions
        Dim opts As New JsonSerializerOptions With {
            .WriteIndented = True,
            .PropertyNameCaseInsensitive = True
        }
        opts.Converters.Add(New JsonStringEnumConverter())
        Return opts
    End Function

    Public Shared Function GetStorePath(Optional portfolioRoot As String = Nothing) As String
        Dim root = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        Return Path.Combine(root, FileName)
    End Function

    Public Shared Function Load(Optional portfolioRoot As String = Nothing) As VoiceSettingsData
        SyncLock StoreLock
            Return LoadCore(GetStorePath(portfolioRoot))
        End SyncLock
    End Function

    Public Shared Sub Save(settings As VoiceSettingsData, Optional portfolioRoot As String = Nothing)
        If settings Is Nothing Then Throw New ArgumentNullException(NameOf(settings))
        AssertSettingsHaveNoCredentials(settings)

        Dim sanitized = SanitizeSettings(settings)
        sanitized.UpdatedAtUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)

        SyncLock StoreLock
            SaveCore(GetStorePath(portfolioRoot), sanitized)
        End SyncLock
    End Sub

    Public Shared Function GetRecordingsDirectory(Optional tempRoot As String = Nothing) As String
        Dim baseTemp = If(String.IsNullOrWhiteSpace(tempRoot), Path.GetTempPath(), tempRoot.Trim())
        Return Path.GetFullPath(Path.Combine(baseTemp, RecordingFolderName))
    End Function

    Public Shared Function EnsureRecordingsDirectory(Optional tempRoot As String = Nothing) As String
        Dim dir = GetRecordingsDirectory(tempRoot)
        If Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If
        Return dir
    End Function

    Public Shared Function CreateRecordingPath(
        Optional tempRoot As String = Nothing,
        Optional timestampUtc As DateTime? = Nothing) As String

        Dim dir = EnsureRecordingsDirectory(tempRoot)
        Dim stamp = If(timestampUtc.HasValue, timestampUtc.Value.ToUniversalTime(), DateTime.UtcNow)
        Dim suffix = Guid.NewGuid().ToString("N", CultureInfo.InvariantCulture).Substring(0, 8)
        Dim fileName = String.Format(CultureInfo.InvariantCulture, "voice-{0:yyyyMMdd-HHmmss}-{1}.wav", stamp, suffix)
        Return Path.Combine(dir, fileName)
    End Function

    Public Shared Function IsManagedRecordingPath(wavPath As String, Optional tempRoot As String = Nothing) As Boolean
        If String.IsNullOrWhiteSpace(wavPath) Then Return False
        Try
            Dim managedDir = GetRecordingsDirectory(tempRoot).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            Dim managedPrefix = managedDir & Path.DirectorySeparatorChar
            Dim fullCandidate = Path.GetFullPath(wavPath.Trim())
            If Not fullCandidate.StartsWith(managedPrefix, StringComparison.OrdinalIgnoreCase) Then
                Return False
            End If
            Return String.Equals(Path.GetExtension(fullCandidate), ".wav", StringComparison.OrdinalIgnoreCase)
        Catch
            Return False
        End Try
    End Function

    ''' <summary>
    ''' Removes only cancelled capture files residing inside the managed pq_voice directory.
    ''' Completed recordings are preserved intact for task attachment (CANONR-0935 Section 7 choice 3).
    ''' </summary>
    Public Shared Function CleanupCancelledRecording(wavPath As String, Optional tempRoot As String = Nothing) As Boolean
        If Not IsManagedRecordingPath(wavPath, tempRoot) Then Return False
        Dim fullPath = Path.GetFullPath(wavPath.Trim())
        If Not File.Exists(fullPath) Then Return False
        FileDoCli.DeletePath(fullPath, permanent:=True, noUndo:=True, ignoreErrors:=True)
        Return Not File.Exists(fullPath)
    End Function

    Private Shared Function LoadCore(filePath As String) As VoiceSettingsData
        Dim fallback = VoiceSettingsData.CreateDefault()
        If String.IsNullOrWhiteSpace(filePath) OrElse Not File.Exists(filePath) Then
            Return fallback
        End If

        Try
            Dim json = ReadSettingsText(filePath)
            If String.IsNullOrWhiteSpace(json) Then Return fallback
            Dim parsed = JsonSerializer.Deserialize(Of VoiceSettingsData)(json, JsonOptions)
            If parsed Is Nothing Then Return fallback
            Return SanitizeSettings(parsed)
        Catch
            ' Corrupt or unreadable settings fall back cleanly to safe local-offline defaults.
            Return fallback
        End Try
    End Function

    Private Shared Function ReadSettingsText(filePath As String) As String
        Try
            Return FileDoCli.ReadAllText(filePath)
        Catch ex As IOException
            ' Non-locking shared read fallback when another window briefly holds the file.
            Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                Using sr As New StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks:=True)
                    Return sr.ReadToEnd()
                End Using
            End Using
        End Try
    End Function

    Private Shared Sub SaveCore(filePath As String, settings As VoiceSettingsData)
        If String.IsNullOrWhiteSpace(filePath) OrElse settings Is Nothing Then Return

        Dim dir = Path.GetDirectoryName(filePath)
        If Not String.IsNullOrEmpty(dir) AndAlso Not Directory.Exists(dir) Then
            FileDoCli.CreateDirectory(dir, permanent:=True)
        End If

        Dim json = JsonSerializer.Serialize(settings, JsonOptions)
        FileDoCli.WriteAllText(filePath, json, replace:=True)
    End Sub

    Private Shared Function SanitizeSettings(raw As VoiceSettingsData) As VoiceSettingsData
        Dim clean = VoiceSettingsData.CreateDefault()
        clean.SchemaVersion = CurrentSchemaVersion
        If raw Is Nothing Then Return clean

        If [Enum].IsDefined(GetType(VoiceLanguageMode), raw.DefaultLanguage) Then
            clean.DefaultLanguage = raw.DefaultLanguage
        End If

        clean.CloudFallbackEnabled = raw.CloudFallbackEnabled
        If clean.CloudFallbackEnabled AndAlso [Enum].IsDefined(GetType(VoiceEngineKind), raw.EngineKind) Then
            clean.EngineKind = raw.EngineKind
        Else
            ' Never permit CloudFallback engine selection while CloudFallbackEnabled is False.
            clean.EngineKind = VoiceEngineKind.LocalOffline
        End If

        clean.AlwaysAttachAudio = raw.AlwaysAttachAudio
        clean.HotkeyEnabled = raw.HotkeyEnabled

        Dim deviceId = If(raw.SelectedDeviceId, "").Trim()
        clean.SelectedDeviceId = If(VoiceMetadata.ContainsCredentialToken(deviceId), "", deviceId)

        Dim hotkey = If(raw.HotkeySpec, "").Trim()
        If hotkey.Length = 0 OrElse VoiceMetadata.ContainsCredentialToken(hotkey) Then
            clean.HotkeySpec = DefaultHotkeySpec
        Else
            clean.HotkeySpec = hotkey
        End If

        Dim cliPath = If(raw.LocalCliPath, "").Trim()
        clean.LocalCliPath = If(VoiceMetadata.ContainsCredentialToken(cliPath), "", cliPath)

        Dim modelPath = If(raw.LocalModelPath, "").Trim()
        clean.LocalModelPath = If(VoiceMetadata.ContainsCredentialToken(modelPath), "", modelPath)

        clean.UpdatedAtUtc = If(raw.UpdatedAtUtc, "").Trim()
        Return clean
    End Function

    Private Shared Sub AssertSettingsHaveNoCredentials(settings As VoiceSettingsData)
        If settings Is Nothing Then Return
        VoiceMetadata.AssertNoCredentialTokens(settings.SelectedDeviceId, "voice selected device id")
        VoiceMetadata.AssertNoCredentialTokens(settings.HotkeySpec, "voice hotkey specification")
        VoiceMetadata.AssertNoCredentialTokens(settings.LocalCliPath, "voice local CLI path")
        VoiceMetadata.AssertNoCredentialTokens(settings.LocalModelPath, "voice local model path")
    End Sub
End Class
