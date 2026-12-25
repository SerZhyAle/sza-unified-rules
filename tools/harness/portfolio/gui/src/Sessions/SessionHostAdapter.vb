Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Runtime.InteropServices

''' <summary>
''' External terminal fallback implementation of ISessionHostAdapter with PID + start-time tracking,
''' Win32 foreground window focus/activation, and pop-out support.
''' </summary>
Public Class ExternalTerminalSessionHost
    Implements ISessionHostAdapter

    Public Const DefaultHostId As String = "external-terminal"

    Private Const SwShow As Integer = 5
    Private Const SwRestore As Integer = 9
    Private Const AsfwAny As Integer = -1

    Private Delegate Function EnumWindowsProc(hWnd As IntPtr, lParam As IntPtr) As Boolean

    <DllImport("user32.dll")>
    Private Shared Function IsWindow(hWnd As IntPtr) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function IsWindowVisible(hWnd As IntPtr) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function IsIconic(hWnd As IntPtr) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function ShowWindow(hWnd As IntPtr, nCmdShow As Integer) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function SetForegroundWindow(hWnd As IntPtr) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function BringWindowToTop(hWnd As IntPtr) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function GetForegroundWindow() As IntPtr
    End Function

    <DllImport("user32.dll")>
    Private Shared Function GetWindowThreadProcessId(hWnd As IntPtr, ByRef lpdwProcessId As UInteger) As UInteger
    End Function

    <DllImport("user32.dll")>
    Private Shared Function AttachThreadInput(idAttach As UInteger, idAttachTo As UInteger, fAttach As Boolean) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function AllowSetForegroundWindow(dwProcessId As Integer) As Boolean
    End Function

    <DllImport("user32.dll")>
    Private Shared Function EnumWindows(lpEnumFunc As EnumWindowsProc, lParam As IntPtr) As Boolean
    End Function

    <DllImport("kernel32.dll")>
    Private Shared Function GetCurrentThreadId() As UInteger
    End Function

    Private NotInheritable Class TrackedProcessInfo
        Public Property SessionId As String = ""
        Public Property ProcessId As Integer = 0
        Public Property StartTimeUtc As DateTime?
        Public Property WindowHandle As Long = 0
    End Class

    Private ReadOnly _trackLock As New Object()
    Private ReadOnly _tracked As New Dictionary(Of String, TrackedProcessInfo)(StringComparer.OrdinalIgnoreCase)

    Public ReadOnly Property HostId As String Implements ISessionHostAdapter.HostId
        Get
            Return DefaultHostId
        End Get
    End Property

    Public ReadOnly Property DisplayName As String Implements ISessionHostAdapter.DisplayName
        Get
            Return "External terminal"
        End Get
    End Property

    Public ReadOnly Property IsEmbedded As Boolean Implements ISessionHostAdapter.IsEmbedded
        Get
            Return False
        End Get
    End Property

    Public ReadOnly Property IsAvailable As Boolean Implements ISessionHostAdapter.IsAvailable
        Get
            Return True
        End Get
    End Property

    Public ReadOnly Property SupportsPopOut As Boolean Implements ISessionHostAdapter.SupportsPopOut
        Get
            Return True
        End Get
    End Property

    Public Shared Function BuildWindowTitle(request As SessionLaunchRequest) As String
        If request Is Nothing Then Return "PQShell Session"
        Dim runtimeLabel = SessionRuntimeMetadata.GetDisplayName(request.Runtime)
        Dim repo = If(request.RepoKey, "").Trim()
        Dim ticket = If(request.TicketId, "").Trim()
        Dim title = If(request.DisplayTitle, "").Trim()
        If title.Length > 0 Then Return title
        If repo.Length > 0 AndAlso ticket.Length > 0 Then
            Return $"PQShell: {runtimeLabel} - {repo} [{ticket}]"
        End If
        If repo.Length > 0 Then
            Return $"PQShell: {runtimeLabel} - {repo}"
        End If
        If ticket.Length > 0 Then
            Return $"PQShell: {runtimeLabel} [{ticket}]"
        End If
        Return $"PQShell: {runtimeLabel}"
    End Function

    Public Shared Function IsSameProcessAlive(pid As Integer, expectedStartUtc As DateTime?) As Boolean
        If pid <= 0 Then Return False
        Try
            Using proc = Process.GetProcessById(pid)
                If proc.HasExited Then Return False
                If expectedStartUtc.HasValue Then
                    Try
                        Dim actualStartUtc = proc.StartTime.ToUniversalTime()
                        Dim diff = Math.Abs((actualStartUtc - expectedStartUtc.Value.ToUniversalTime()).TotalSeconds)
                        If diff >= 2.0 Then Return False
                    Catch
                        ' If StartTime cannot be queried on a protected process, PID liveness alone is used.
                    End Try
                End If
                Return True
            End Using
        Catch
            Return False
        End Try
    End Function

    Public Shared Function FindWindowForProcess(pid As Integer) As IntPtr
        If pid <= 0 Then Return IntPtr.Zero
        Try
            Using proc = Process.GetProcessById(pid)
                If proc.HasExited Then Return IntPtr.Zero
                Dim mainHandle = proc.MainWindowHandle
                If mainHandle <> IntPtr.Zero AndAlso IsWindow(mainHandle) Then
                    Return mainHandle
                End If
            End Using
        Catch
            Return IntPtr.Zero
        End Try

        Dim targetPid = CUInt(pid)
        Dim visibleMatch As IntPtr = IntPtr.Zero
        Dim hiddenMatch As IntPtr = IntPtr.Zero

        Dim callback As EnumWindowsProc = Function(hWnd As IntPtr, lParam As IntPtr) As Boolean
                                              Dim wPid As UInteger = 0UI
                                              GetWindowThreadProcessId(hWnd, wPid)
                                              If wPid = targetPid Then
                                                  If IsWindowVisible(hWnd) Then
                                                      visibleMatch = hWnd
                                                      Return False
                                                  ElseIf hiddenMatch = IntPtr.Zero Then
                                                      hiddenMatch = hWnd
                                                  End If
                                              End If
                                              Return True
                                          End Function

        Try
            EnumWindows(callback, IntPtr.Zero)
        Catch
        End Try
        GC.KeepAlive(callback)

        Return If(visibleMatch <> IntPtr.Zero, visibleMatch, hiddenMatch)
    End Function

    Public Shared Function ActivateWindow(hWnd As IntPtr) As Boolean
        If hWnd = IntPtr.Zero Then Return False
        Try
            If Not IsWindow(hWnd) Then Return False
            ShowWindow(hWnd, If(IsIconic(hWnd), SwRestore, SwShow))
            AllowSetForegroundWindow(AsfwAny)

            Dim fg = GetForegroundWindow()
            Dim dummyPid As UInteger = 0UI
            Dim fgThread = If(fg <> IntPtr.Zero, GetWindowThreadProcessId(fg, dummyPid), 0UI)
            Dim targetThread = GetWindowThreadProcessId(hWnd, dummyPid)
            Dim currentThread = GetCurrentThreadId()

            Dim attachedFg = False
            Dim attachedTarget = False
            Try
                If fgThread <> 0UI AndAlso fgThread <> currentThread Then
                    attachedFg = AttachThreadInput(currentThread, fgThread, True)
                End If
                If targetThread <> 0UI AndAlso targetThread <> currentThread AndAlso targetThread <> fgThread Then
                    attachedTarget = AttachThreadInput(currentThread, targetThread, True)
                End If
                BringWindowToTop(hWnd)
                Return SetForegroundWindow(hWnd) OrElse GetForegroundWindow() = hWnd
            Finally
                If attachedTarget Then AttachThreadInput(currentThread, targetThread, False)
                If attachedFg Then AttachThreadInput(currentThread, fgThread, False)
            End Try
        Catch
            Return False
        End Try
    End Function

    Public Function Launch(request As SessionLaunchRequest, command As SessionCommandSpec) As SessionHostLaunchResult Implements ISessionHostAdapter.Launch
        If request Is Nothing Then
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = "Session launch request cannot be null."
            }
        End If
        If command Is Nothing Then
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = "Session command spec cannot be null."
            }
        End If

        Try
            SessionCommandBuilder.ValidateNoCredentials(command)
        Catch ex As Exception
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = ex.Message
            }
        End Try

        Dim workDir = If(Not String.IsNullOrWhiteSpace(command.WorkingDirectory), command.WorkingDirectory, If(request.RepoPath, "")).Trim()
        If workDir.Length > 0 AndAlso Not Directory.Exists(workDir) Then
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = $"Working directory not found: {workDir}"
            }
        End If

        Dim psi As New ProcessStartInfo With {
            .UseShellExecute = False
        }
        If workDir.Length > 0 Then
            psi.WorkingDirectory = workDir
        End If

        If command.Runtime = SessionRuntimeKind.RobotPass Then
            psi.FileName = command.Executable
            If command.Arguments IsNot Nothing Then
                For Each arg In command.Arguments
                    psi.ArgumentList.Add(arg)
                Next
            End If
        Else
            Dim title = BuildWindowTitle(request)
            Dim pwshCmd = $"$Host.UI.RawUI.WindowTitle = {SessionCommandBuilder.QuotePowerShellArgument(title)}; {command.PowerShellCommand}"
            psi.FileName = PqCli.PwshExePath
            psi.ArgumentList.Add("-NoExit")
            psi.ArgumentList.Add("-Command")
            psi.ArgumentList.Add(pwshCmd)
        End If

        If psi.Environment.ContainsKey("ELECTRON_RUN_AS_NODE") Then
            psi.Environment.Remove("ELECTRON_RUN_AS_NODE")
        End If

        If command.EnvironmentOverrides IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In command.EnvironmentOverrides
                If SessionCommandBuilder.IsForbiddenCredentialEnvName(kv.Key) Then
                    Return New SessionHostLaunchResult With {
                        .Success = False,
                        .HostId = DefaultHostId,
                        .ErrorMessage = $"Refusing forbidden credential environment variable '{kv.Key}'."
                    }
                End If
                If kv.Value Is Nothing Then
                    psi.Environment.Remove(kv.Key)
                Else
                    psi.Environment(kv.Key) = kv.Value
                End If
            Next
        End If

        If Not String.IsNullOrWhiteSpace(request.SessionId) Then
            psi.Environment("SZA_SESSION_ID") = request.SessionId.Trim()
        End If

        Try
            Using proc = Process.Start(psi)
                If proc Is Nothing Then
                    Return New SessionHostLaunchResult With {
                        .Success = False,
                        .HostId = DefaultHostId,
                        .ErrorMessage = $"Failed to start {psi.FileName}."
                    }
                End If

                Dim pid = proc.Id
                Dim startUtc As DateTime? = Nothing
                Try
                    startUtc = proc.StartTime.ToUniversalTime()
                Catch
                End Try

                Dim hwnd As Long = 0
                Try
                    hwnd = proc.MainWindowHandle.ToInt64()
                Catch
                End Try

                If Not String.IsNullOrWhiteSpace(request.SessionId) Then
                    SyncLock _trackLock
                        _tracked(request.SessionId.Trim()) = New TrackedProcessInfo With {
                            .SessionId = request.SessionId.Trim(),
                            .ProcessId = pid,
                            .StartTimeUtc = startUtc,
                            .WindowHandle = hwnd
                        }
                    End SyncLock
                End If

                Return New SessionHostLaunchResult With {
                    .Success = True,
                    .HostId = DefaultHostId,
                    .HostHandle = $"ext:{pid.ToString(CultureInfo.InvariantCulture)}",
                    .ProcessId = pid,
                    .WindowHandle = hwnd
                }
            End Using
        Catch ex As Exception
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = $"Cannot start {psi.FileName}: {ex.Message}"
            }
        End Try
    End Function

    Public Function Focus(record As SessionRecord) As Boolean Implements ISessionHostAdapter.Focus
        If record Is Nothing Then Return False

        Dim hwnd = If(record.WindowHandle <> 0, New IntPtr(record.WindowHandle), IntPtr.Zero)
        If hwnd <> IntPtr.Zero AndAlso Not IsWindow(hwnd) Then
            hwnd = IntPtr.Zero
        End If

        Dim trackedInfo As TrackedProcessInfo = GetTracked(record.SessionId)
        If hwnd = IntPtr.Zero AndAlso trackedInfo IsNot Nothing AndAlso trackedInfo.WindowHandle <> 0 Then
            Dim candidate = New IntPtr(trackedInfo.WindowHandle)
            If IsWindow(candidate) Then hwnd = candidate
        End If

        If hwnd = IntPtr.Zero Then
            Dim pid = If(record.ProcessId > 0, record.ProcessId, If(trackedInfo IsNot Nothing, trackedInfo.ProcessId, 0))
            If pid > 0 Then
                hwnd = FindWindowForProcess(pid)
                If hwnd <> IntPtr.Zero Then
                    record.WindowHandle = hwnd.ToInt64()
                    If trackedInfo IsNot Nothing Then
                        SyncLock _trackLock
                            trackedInfo.WindowHandle = hwnd.ToInt64()
                        End SyncLock
                    End If
                End If
            End If
        End If

        If hwnd = IntPtr.Zero Then Return False
        Return ActivateWindow(hwnd)
    End Function

    Public Function PopOut(record As SessionRecord, command As SessionCommandSpec) As SessionHostLaunchResult Implements ISessionHostAdapter.PopOut
        If record Is Nothing Then
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = "Session record cannot be null."
            }
        End If

        If String.Equals(record.HostId, DefaultHostId, StringComparison.OrdinalIgnoreCase) AndAlso IsAlive(record) Then
            Focus(record)
            Return New SessionHostLaunchResult With {
                .Success = True,
                .HostId = DefaultHostId,
                .HostHandle = If(String.IsNullOrWhiteSpace(record.HostHandle), $"ext:{record.ProcessId.ToString(CultureInfo.InvariantCulture)}", record.HostHandle),
                .ProcessId = record.ProcessId,
                .WindowHandle = record.WindowHandle
            }
        End If

        Dim effectiveCmd As SessionCommandSpec
        Try
            effectiveCmd = If(command, SessionCommandBuilder.BuildResume(record))
        Catch ex As Exception
            Return New SessionHostLaunchResult With {
                .Success = False,
                .HostId = DefaultHostId,
                .ErrorMessage = ex.Message
            }
        End Try

        Dim req As New SessionLaunchRequest With {
            .SessionId = record.SessionId,
            .Scope = record.Scope,
            .Runtime = record.Runtime,
            .RepoKey = record.RepoKey,
            .RepoPath = record.RepoPath,
            .TicketId = record.TicketId,
            .TicketTitle = record.TicketTitle,
            .PresetId = record.PresetId,
            .PresetName = record.PresetName,
            .ModelOverride = record.Model,
            .EffortOverride = record.Effort,
            .Safety = record.Safety,
            .HoldRobots = record.HoldRobots,
            .ResumeSessionId = record.RuntimeSessionId,
            .IsResume = True,
            .PreferExternalTerminal = True
        }
        Return Launch(req, effectiveCmd)
    End Function

    Public Function IsAlive(record As SessionRecord) As Boolean Implements ISessionHostAdapter.IsAlive
        If record Is Nothing Then Return False
        Dim trackedInfo = GetTracked(record.SessionId)
        Dim pid = If(record.ProcessId > 0, record.ProcessId, If(trackedInfo IsNot Nothing, trackedInfo.ProcessId, 0))
        If pid <= 0 Then Return False

        Dim expectedStart As DateTime? = Nothing
        If trackedInfo IsNot Nothing AndAlso trackedInfo.ProcessId = pid Then
            expectedStart = trackedInfo.StartTimeUtc
        ElseIf Not String.IsNullOrWhiteSpace(record.StartedAtUtc) Then
            Dim parsed As DateTimeOffset
            If DateTimeOffset.TryParse(record.StartedAtUtc, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsed) Then
                expectedStart = parsed.UtcDateTime
            End If
        End If

        Dim alive = IsSameProcessAlive(pid, expectedStart)
        If Not alive AndAlso trackedInfo IsNot Nothing Then
            RemoveTracked(record.SessionId)
        End If
        Return alive
    End Function

    Public Function Terminate(record As SessionRecord) As Boolean Implements ISessionHostAdapter.Terminate
        If record Is Nothing Then Return False
        Dim trackedInfo = GetTracked(record.SessionId)
        Dim pid = If(record.ProcessId > 0, record.ProcessId, If(trackedInfo IsNot Nothing, trackedInfo.ProcessId, 0))
        If pid <= 0 Then Return False

        Dim expectedStart As DateTime? = Nothing
        If trackedInfo IsNot Nothing AndAlso trackedInfo.ProcessId = pid Then
            expectedStart = trackedInfo.StartTimeUtc
        ElseIf Not String.IsNullOrWhiteSpace(record.StartedAtUtc) Then
            Dim parsed As DateTimeOffset
            If DateTimeOffset.TryParse(record.StartedAtUtc, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsed) Then
                expectedStart = parsed.UtcDateTime
            End If
        End If

        If Not IsSameProcessAlive(pid, expectedStart) Then
            RemoveTracked(record.SessionId)
            Return False
        End If

        Try
            Using proc = Process.GetProcessById(pid)
                If proc.HasExited Then
                    RemoveTracked(record.SessionId)
                    Return False
                End If
                proc.Kill(entireProcessTree:=True)
            End Using
            RemoveTracked(record.SessionId)
            Return True
        Catch
            RemoveTracked(record.SessionId)
            Return False
        End Try
    End Function

    Private Function GetTracked(sessionId As String) As TrackedProcessInfo
        If String.IsNullOrWhiteSpace(sessionId) Then Return Nothing
        SyncLock _trackLock
            Dim info As TrackedProcessInfo = Nothing
            If _tracked.TryGetValue(sessionId.Trim(), info) Then Return info
            Return Nothing
        End SyncLock
    End Function

    Private Sub RemoveTracked(sessionId As String)
        If String.IsNullOrWhiteSpace(sessionId) Then Return
        SyncLock _trackLock
            _tracked.Remove(sessionId.Trim())
        End SyncLock
    End Sub
End Class

''' <summary>
''' Thread-safe registry for ISessionHostAdapter implementations.
''' Promotes an available embedded host (CANONR-0931 Embedded Deck) as the default once registered,
''' while keeping ExternalTerminalSessionHost permanently available as the fallback.
''' </summary>
Public NotInheritable Class SessionHostRegistry
    Private Shared ReadOnly RegistryLock As New Object()
    Private Shared ReadOnly _externalFallback As ISessionHostAdapter = New ExternalTerminalSessionHost()
    Private Shared ReadOnly _hosts As New Dictionary(Of String, ISessionHostAdapter)(StringComparer.OrdinalIgnoreCase) From {
        {ExternalTerminalSessionHost.DefaultHostId, _externalFallback}
    }
    Private Shared _preferredEmbeddedHost As ISessionHostAdapter

    Private Sub New()
    End Sub

    Public Shared ReadOnly Property ExternalFallback As ISessionHostAdapter
        Get
            Return _externalFallback
        End Get
    End Property

    Public Shared ReadOnly Property HasEmbeddedHost As Boolean
        Get
            SyncLock RegistryLock
                Return _preferredEmbeddedHost IsNot Nothing AndAlso _preferredEmbeddedHost.IsAvailable
            End SyncLock
        End Get
    End Property

    Public Shared Sub Register(adapter As ISessionHostAdapter)
        If adapter Is Nothing Then Throw New ArgumentNullException(NameOf(adapter))
        Dim id = If(adapter.HostId, "").Trim()
        If id.Length = 0 Then Throw New ArgumentException("Session host adapter HostId cannot be empty.", NameOf(adapter))

        SyncLock RegistryLock
            _hosts(id) = adapter
            If adapter.IsEmbedded Then
                _preferredEmbeddedHost = adapter
            ElseIf _preferredEmbeddedHost IsNot Nothing AndAlso String.Equals(_preferredEmbeddedHost.HostId, id, StringComparison.OrdinalIgnoreCase) Then
                _preferredEmbeddedHost = FindAvailableEmbeddedHostLocked()
            End If
        End SyncLock
    End Sub

    Public Shared Sub Unregister(hostId As String)
        If String.IsNullOrWhiteSpace(hostId) Then Return
        Dim trimmed = hostId.Trim()
        If String.Equals(trimmed, ExternalTerminalSessionHost.DefaultHostId, StringComparison.OrdinalIgnoreCase) Then
            Return
        End If

        SyncLock RegistryLock
            _hosts.Remove(trimmed)
            If _preferredEmbeddedHost IsNot Nothing AndAlso String.Equals(_preferredEmbeddedHost.HostId, trimmed, StringComparison.OrdinalIgnoreCase) Then
                _preferredEmbeddedHost = FindAvailableEmbeddedHostLocked()
            End If
        End SyncLock
    End Sub

    Public Shared Sub ResetToDefault()
        SyncLock RegistryLock
            _hosts.Clear()
            _hosts(ExternalTerminalSessionHost.DefaultHostId) = _externalFallback
            _preferredEmbeddedHost = Nothing
        End SyncLock
    End Sub

    Public Shared Function GetDefaultHost(Optional preferExternal As Boolean = False) As ISessionHostAdapter
        SyncLock RegistryLock
            If Not preferExternal Then
                If _preferredEmbeddedHost IsNot Nothing AndAlso _preferredEmbeddedHost.IsAvailable Then
                    Return _preferredEmbeddedHost
                End If
                Dim discovered = FindAvailableEmbeddedHostLocked()
                If discovered IsNot Nothing Then
                    _preferredEmbeddedHost = discovered
                    Return discovered
                End If
            End If
            Return _externalFallback
        End SyncLock
    End Function

    Public Shared Function ResolveHost(Optional hostId As String = Nothing, Optional preferExternal As Boolean = False) As ISessionHostAdapter
        If Not String.IsNullOrWhiteSpace(hostId) Then
            SyncLock RegistryLock
                Dim found As ISessionHostAdapter = Nothing
                If _hosts.TryGetValue(hostId.Trim(), found) AndAlso found IsNot Nothing AndAlso found.IsAvailable Then
                    Return found
                End If
            End SyncLock
        End If
        Return GetDefaultHost(preferExternal)
    End Function

    Public Shared Function GetRegisteredHosts() As List(Of ISessionHostAdapter)
        SyncLock RegistryLock
            Return New List(Of ISessionHostAdapter)(_hosts.Values)
        End SyncLock
    End Function

    Private Shared Function FindAvailableEmbeddedHostLocked() As ISessionHostAdapter
        For Each host In _hosts.Values
            If host IsNot Nothing AndAlso host.IsEmbedded AndAlso host.IsAvailable Then
                Return host
            End If
        Next
        Return Nothing
    End Function
End Class
