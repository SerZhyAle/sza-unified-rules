Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions

''' <summary>
''' Platform and tooling metadata extracted read-only from a project repository.
''' </summary>
Public Class LauncherProjectMetadata
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property Role As String = ""
    Public Property Overlays As New List(Of String)()
    Public Property Channels As New List(Of String)()
    Public Property ProfileCommands As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
    Public Property DeliveryBuildCommand As String = ""
    Public Property DeliveryVersionCommand As String = ""
    Public Property HasDeliveryConfig As Boolean = False
    Public Property HasAndroidProfile As Boolean = False
    Public Property DefaultAndroidFlavor As String = ""
    Public Property HasGradleWrapper As Boolean = False
    Public Property HasDotnetProject As Boolean = False
    Public Property HasPackageJson As Boolean = False
    Public Property HasRootBuildScript As Boolean = False

    Public ReadOnly Property IsCanonRepo As Boolean
        Get
            Return String.Equals(If(Role, "").Trim(), "canon-home", StringComparison.OrdinalIgnoreCase)
        End Get
    End Property

    Public ReadOnly Property IsAndroidProject As Boolean
        Get
            If HasOverlay("B") OrElse HasAndroidProfile OrElse HasGradleWrapper Then Return True
            Return Channels.Any(Function(c) c.IndexOf("play", StringComparison.OrdinalIgnoreCase) >= 0 OrElse c.IndexOf("android", StringComparison.OrdinalIgnoreCase) >= 0)
        End Get
    End Property

    Public ReadOnly Property IsWindowsDesktopProject As Boolean
        Get
            If IsCanonRepo Then Return False
            If HasOverlay("A") Then Return True
            Return Channels.Any(Function(c) c.IndexOf("winget", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
                                            c.IndexOf("msstore", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
                                            c.IndexOf("microsoft-store", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
                                            c.IndexOf("inno", StringComparison.OrdinalIgnoreCase) >= 0 OrElse
                                            c.IndexOf("wix", StringComparison.OrdinalIgnoreCase) >= 0)
        End Get
    End Property

    Public ReadOnly Property IsWebProject As Boolean
        Get
            If HasOverlay("D") OrElse HasOverlay("E") Then Return True
            If HasPackageJson AndAlso Not IsAndroidProject AndAlso Not IsWindowsDesktopProject AndAlso Not IsCanonRepo Then Return True
            Return False
        End Get
    End Property

    Public ReadOnly Property IsDeliverableProject As Boolean
        Get
            If IsCanonRepo Then Return False
            Return HasDeliveryConfig OrElse HasRootBuildScript OrElse IsAndroidProject OrElse IsWindowsDesktopProject
        End Get
    End Property

    Public Function HasOverlay(overlayCode As String) As Boolean
        If String.IsNullOrWhiteSpace(overlayCode) OrElse Overlays Is Nothing Then Return False
        Dim target = overlayCode.Trim()
        Return Overlays.Any(Function(o) String.Equals(If(o, "").Trim(), target, StringComparison.OrdinalIgnoreCase))
    End Function
End Class

''' <summary>
''' Read-only, platform-aware auto-discovery of project checks, builds, tests, app launches,
''' delivery scripts, and stage commands grouped into the 8 LauncherCategory buckets.
''' Never modifies files inside any project repository.
''' </summary>
Public NotInheritable Class LauncherDiscoveryService
    Private Shared ReadOnly InternalSegments As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        "lib", "temp", "plan", ".git", "node_modules", "obj", "bin", ".vs", "packages"
    }

    Private Shared ReadOnly NpmLifecycleScripts As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase) From {
        "preinstall", "postinstall", "prepare", "prepublish", "prepublishonly", "prepack", "postpack"
    }

    Private Sub New()
    End Sub

    Public Shared Function ResolveHarnessRoot(Optional harnessRootOverride As String = Nothing) As String
        If Not String.IsNullOrWhiteSpace(harnessRootOverride) Then
            Return Path.GetFullPath(harnessRootOverride.Trim())
        End If
        Return Path.GetFullPath(Path.Combine(PqCli.PortfolioDir, ".."))
    End Function

    Public Shared Function IsInternalHelperPath(relativePath As String) As Boolean
        If String.IsNullOrWhiteSpace(relativePath) Then Return True
        Dim normalized = relativePath.Trim().Replace("\"c, "/"c)
        Dim parts = normalized.Split("/"c, StringSplitOptions.RemoveEmptyEntries)
        If parts.Length = 0 Then Return True

        For i = 0 To parts.Length - 2
            If InternalSegments.Contains(parts(i)) Then Return True
        Next

        Dim fileName = parts(parts.Length - 1)
        If fileName.StartsWith("_", StringComparison.Ordinal) Then Return True
        Return False
    End Function

    Public Shared Function InspectProjectMetadata(repoPath As String) As LauncherProjectMetadata
        Dim meta As New LauncherProjectMetadata()
        If String.IsNullOrWhiteSpace(repoPath) OrElse Not Directory.Exists(repoPath) Then Return meta

        Dim fullRoot = Path.GetFullPath(repoPath)
        meta.RepoPath = fullRoot

        ' 1. .sza-canon.json (overlay, role, channels)
        Dim canonPath = Path.Combine(fullRoot, ".sza-canon.json")
        If File.Exists(canonPath) Then
            Try
                Dim raw = FileDoCli.ReadAllText(canonPath)
                Using doc = JsonDocument.Parse(raw)
                    Dim root = doc.RootElement
                    If root.ValueKind = JsonValueKind.Object Then
                        meta.Role = ReadStringProp(root, "role")
                        ReadStringOrArrayProp(root, "overlay", meta.Overlays)
                        ReadStringOrArrayProp(root, "channels", meta.Channels)
                    End If
                End Using
            Catch
            End Try
        End If

        ' 2. .sza-profile.json (commands.*, delivery.*, android.*)
        Dim profilePath = Path.Combine(fullRoot, ".sza-profile.json")
        If File.Exists(profilePath) Then
            Try
                Dim raw = FileDoCli.ReadAllText(profilePath)
                Using doc = JsonDocument.Parse(raw)
                    Dim root = doc.RootElement
                    If root.ValueKind = JsonValueKind.Object Then
                        Dim cmdsEl As JsonElement
                        If root.TryGetProperty("commands", cmdsEl) AndAlso cmdsEl.ValueKind = JsonValueKind.Object Then
                            For Each prop In cmdsEl.EnumerateObject()
                                Dim key = If(prop.Name, "").Trim()
                                If key.Length = 0 OrElse key.StartsWith("$", StringComparison.Ordinal) Then Continue For
                                If key.EndsWith("SkipReason", StringComparison.OrdinalIgnoreCase) Then Continue For
                                If prop.Value.ValueKind <> JsonValueKind.String Then Continue For
                                Dim val = If(prop.Value.GetString(), "").Trim()
                                If val.Length > 0 Then
                                    meta.ProfileCommands(key) = val
                                End If
                            Next
                        End If

                        Dim deliveryEl As JsonElement
                        If root.TryGetProperty("delivery", deliveryEl) AndAlso deliveryEl.ValueKind = JsonValueKind.Object Then
                            meta.HasDeliveryConfig = True
                            meta.DeliveryBuildCommand = ReadStringProp(deliveryEl, "buildCommand")
                            meta.DeliveryVersionCommand = ReadStringProp(deliveryEl, "versionCommand")
                        End If

                        Dim androidEl As JsonElement
                        If root.TryGetProperty("android", androidEl) AndAlso androidEl.ValueKind = JsonValueKind.Object Then
                            meta.HasAndroidProfile = True
                            meta.DefaultAndroidFlavor = ReadStringProp(androidEl, "defaultFlavor")
                        End If
                    End If
                End Using
            Catch
            End Try
        End If

        ' 3. Filesystem hints
        meta.HasGradleWrapper = File.Exists(Path.Combine(fullRoot, "gradlew.bat")) OrElse File.Exists(Path.Combine(fullRoot, "gradlew"))
        meta.HasPackageJson = File.Exists(Path.Combine(fullRoot, "package.json"))

        Dim dotnetCheckDirs As New List(Of KeyValuePair(Of String, String)) From {
            New KeyValuePair(Of String, String)(fullRoot, "*.sln"),
            New KeyValuePair(Of String, String)(fullRoot, "*.slnx"),
            New KeyValuePair(Of String, String)(fullRoot, "*.csproj"),
            New KeyValuePair(Of String, String)(fullRoot, "*.vbproj"),
            New KeyValuePair(Of String, String)(fullRoot, "build*.ps1")
        }
        Dim srcDir = Path.Combine(fullRoot, "src")
        If Directory.Exists(srcDir) Then
            dotnetCheckDirs.Add(New KeyValuePair(Of String, String)(srcDir, "*.csproj"))
            dotnetCheckDirs.Add(New KeyValuePair(Of String, String)(srcDir, "*.vbproj"))
        End If
        Dim hintListings = FileDoCli.ListChildFilesBatch(dotnetCheckDirs)
        meta.HasDotnetProject = HasNonHelperMatches(hintListings, fullRoot, fullRoot, {"*.sln", "*.slnx", "*.csproj", "*.vbproj"}) OrElse
                                (Directory.Exists(srcDir) AndAlso HasNonHelperMatches(hintListings, fullRoot, srcDir, {"*.csproj", "*.vbproj"}))
        meta.HasRootBuildScript = HasNonHelperMatches(hintListings, fullRoot, fullRoot, {"build*.ps1"})

        Return meta
    End Function

    Public Shared Function ClassifyCommandCategory(name As String, commandLine As String, meta As LauncherProjectMetadata) As LauncherCategory
        Dim combined = (If(name, "") & " " & If(commandLine, "")).ToLowerInvariant()

        If combined.Contains("build-deliver") OrElse combined.Contains("deliver") Then
            Return LauncherCategory.DeliverToPhone
        End If
        If combined.Contains("windows-stage") OrElse combined.Contains("stage-check") Then
            Return LauncherCategory.WindowsStage
        End If
        If combined.Contains("android-device") OrElse combined.Contains("adb ") OrElse combined.Contains("installdebug") Then
            Return LauncherCategory.AndroidInstallLaunch
        End If
        If Regex.IsMatch(combined, "\b(check|lint|typecheck|validate|compilecheck|assert-portable|compliance|verify|fmt|format)\b") Then
            Return LauncherCategory.FastChecks
        End If
        If Regex.IsMatch(combined, "\b(test|tests|unittest|pytest|vitest|jest|mocha|spec)\b") Then
            Return LauncherCategory.Tests
        End If
        If meta IsNot Nothing AndAlso meta.IsWindowsDesktopProject AndAlso Regex.IsMatch(combined, "\b(run|launch|start)\b") AndAlso Not combined.Contains("run-tier") AndAlso Not combined.Contains("dryrun") Then
            Return LauncherCategory.RunDesktopApp
        End If
        If Regex.IsMatch(combined, "\b(build|compile|publish|assemble|bundle|package|pack)\b") Then
            Return LauncherCategory.Build
        End If
        Return LauncherCategory.ProjectScripts
    End Function

    Public Shared Function DiscoverGrouped(
        repoKey As String,
        repoPath As String,
        Optional harnessRoot As String = Nothing,
        Optional includeCustomPresets As Boolean = False,
        Optional portfolioRoot As String = Nothing) As Dictionary(Of LauncherCategory, List(Of LauncherAction))

        Dim grouped As New Dictionary(Of LauncherCategory, List(Of LauncherAction))()
        For Each cat In LauncherCategoryMetadata.GetOrderedCategories()
            grouped(cat) = New List(Of LauncherAction)()
        Next

        Dim actions = DiscoverActions(repoKey, repoPath, harnessRoot, includeCustomPresets, portfolioRoot)
        For Each act In actions
            If Not grouped.ContainsKey(act.Category) Then
                grouped(act.Category) = New List(Of LauncherAction)()
            End If
            grouped(act.Category).Add(act)
        Next

        Return grouped
    End Function

    Public Shared Function DiscoverActions(
        repoKey As String,
        repoPath As String,
        Optional harnessRoot As String = Nothing,
        Optional includeCustomPresets As Boolean = False,
        Optional portfolioRoot As String = Nothing) As List(Of LauncherAction)

        Dim results As New List(Of LauncherAction)()
        If String.IsNullOrWhiteSpace(repoPath) OrElse Not Directory.Exists(repoPath) Then Return results

        Dim fullRoot As String
        Try
            fullRoot = Path.GetFullPath(repoPath)
        Catch
            Return results
        End Try

        Dim cleanRepoKey = If(repoKey, "").Trim()
        Dim effectiveHarnessRoot = ResolveHarnessRoot(harnessRoot)
        Dim meta = InspectProjectMetadata(fullRoot)
        meta.RepoKey = cleanRepoKey

        Dim seenCmds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim addUnique As Action(Of LauncherAction) = Sub(act As LauncherAction)
                                                          If act Is Nothing OrElse String.IsNullOrWhiteSpace(act.CommandLine) Then Return
                                                          Dim normCmd = act.CommandLine.Trim()
                                                          If Not seenCmds.Add(normCmd) Then Return
                                                          act.CommandLine = normCmd
                                                          If String.IsNullOrWhiteSpace(act.RepoKey) Then act.RepoKey = cleanRepoKey
                                                          If String.IsNullOrWhiteSpace(act.WorkingDirectory) Then act.WorkingDirectory = fullRoot
                                                          ApplySafetyClassification(act)
                                                          results.Add(act)
                                                      End Sub

        ' Optional user-saved custom presets
        If includeCustomPresets Then
            Dim presets = LauncherPresetStore.GetPresets(cleanRepoKey, portfolioRoot)
            For Each preset In presets
                addUnique(preset.ToLauncherAction(cleanRepoKey, fullRoot))
            Next
        End If

        ' 1-2. .sza-profile.json commands.* and delivery.buildCommand
        For Each kv As KeyValuePair(Of String, String) In meta.ProfileCommands.OrderBy(Function(p) p.Key, StringComparer.OrdinalIgnoreCase)
            Dim cat = ClassifyCommandCategory(kv.Key, kv.Value, meta)
            Dim resNeed = InferResourceNeed(cat, kv.Key, kv.Value)
            addUnique(New LauncherAction With {
                .Id = "profile:" & kv.Key,
                .RepoKey = cleanRepoKey,
                .Name = "commands." & kv.Key,
                .Description = $"Configured in .sza-profile.json (commands.{kv.Key}).",
                .Category = cat,
                .CommandLine = kv.Value,
                .WorkingDirectory = fullRoot,
                .SourceKind = "profile",
                .ResourceNeed = resNeed,
                .RequiredTools = InferRequiredTools(kv.Value),
                .SortOrder = 20
            })
        Next

        If Not String.IsNullOrWhiteSpace(meta.DeliveryBuildCommand) Then
            addUnique(New LauncherAction With {
                .Id = "profile:delivery.buildCommand",
                .RepoKey = cleanRepoKey,
                .Name = "delivery.buildCommand",
                .Description = "Build command configured in .sza-profile.json (delivery.buildCommand).",
                .Category = LauncherCategory.Build,
                .CommandLine = meta.DeliveryBuildCommand,
                .WorkingDirectory = fullRoot,
                .SourceKind = "profile-delivery",
                .ResourceNeed = LauncherResourceNeed.Build,
                .RequiredTools = InferRequiredTools(meta.DeliveryBuildCommand),
                .SortOrder = 25
            })
        End If

        ' Batched directory listing via FileDoCli (root scripts, tools checks, dotnet files)
        Dim toolsDir = Path.Combine(fullRoot, "tools")
        Dim srcDir = Path.Combine(fullRoot, "src")
        Dim requests As New List(Of KeyValuePair(Of String, String)) From {
            New KeyValuePair(Of String, String)(fullRoot, "build*.ps1"),
            New KeyValuePair(Of String, String)(fullRoot, "run*.ps1"),
            New KeyValuePair(Of String, String)(fullRoot, "test*.ps1"),
            New KeyValuePair(Of String, String)(fullRoot, "*.sln"),
            New KeyValuePair(Of String, String)(fullRoot, "*.slnx"),
            New KeyValuePair(Of String, String)(fullRoot, "*.csproj"),
            New KeyValuePair(Of String, String)(fullRoot, "*.vbproj")
        }
        If Directory.Exists(toolsDir) Then
            requests.Add(New KeyValuePair(Of String, String)(toolsDir, "check-*.ps1"))
        End If
        If Directory.Exists(srcDir) Then
            requests.Add(New KeyValuePair(Of String, String)(srcDir, "*.csproj"))
            requests.Add(New KeyValuePair(Of String, String)(srcDir, "*.vbproj"))
        End If

        Dim listings = FileDoCli.ListChildFilesBatch(requests)

        ' 3. Root build*.ps1, run*.ps1, test*.ps1
        AddPowerShellScripts(listings, fullRoot, fullRoot, {"build*.ps1"}, cleanRepoKey, "root-script", meta, addUnique, Function(rel) LauncherCategory.Build, LauncherResourceNeed.Build, 30)
        AddPowerShellScripts(listings, fullRoot, fullRoot, {"run*.ps1"}, cleanRepoKey, "root-script", meta, addUnique, Function(rel) If(meta.IsWindowsDesktopProject, LauncherCategory.RunDesktopApp, LauncherCategory.ProjectScripts), LauncherResourceNeed.None, 40)
        AddPowerShellScripts(listings, fullRoot, fullRoot, {"test*.ps1"}, cleanRepoKey, "root-script", meta, addUnique, Function(rel) LauncherCategory.Tests, LauncherResourceNeed.None, 35)

        ' Optional root deploy.ps1 (always surfaced safely in ProjectScripts, destructive unless -DryRun)
        Dim deployScript = Path.Combine(fullRoot, "deploy.ps1")
        If File.Exists(deployScript) AndAlso Not IsInternalHelperPath("deploy.ps1") Then
            addUnique(New LauncherAction With {
                .Id = "script:deploy.ps1-dryrun",
                .RepoKey = cleanRepoKey,
                .Name = "deploy.ps1 -DryRun",
                .Description = "Dry-run deploy preview without committing or pushing.",
                .Category = LauncherCategory.FastChecks,
                .CommandLine = "pwsh -NoProfile -File ""deploy.ps1"" -DryRun",
                .Executable = "pwsh",
                .Arguments = "-NoProfile -File ""deploy.ps1"" -DryRun",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = deployScript,
                .SourceKind = "root-script",
                .ResourceNeed = LauncherResourceNeed.None,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = 45
            })
        End If

        ' 4. tools/check-*.ps1 -> FastChecks
        If Directory.Exists(toolsDir) Then
            AddPowerShellScripts(listings, fullRoot, toolsDir, {"check-*.ps1"}, cleanRepoKey, "tools-check", meta, addUnique, Function(rel) LauncherCategory.FastChecks, LauncherResourceNeed.None, 25)
        End If

        ' 5. tools/tests/run-tier.ps1
        Dim runTierScript = Path.Combine(fullRoot, "tools", "tests", "run-tier.ps1")
        If File.Exists(runTierScript) Then
            Dim relTier = Path.GetRelativePath(fullRoot, runTierScript).Replace("\"c, "/"c)
            addUnique(New LauncherAction With {
                .Id = "tier:list",
                .RepoKey = cleanRepoKey,
                .Name = "List test tiers",
                .Description = "Lists all registered test gates, suites, tiers, and timings.",
                .Category = LauncherCategory.FastChecks,
                .CommandLine = $"pwsh -NoProfile -File ""{relTier}"" -List",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{relTier}"" -List",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = runTierScript,
                .SourceKind = "run-tier",
                .ResourceNeed = LauncherResourceNeed.None,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = 30
            })
            addUnique(New LauncherAction With {
                .Id = "tier:fast",
                .RepoKey = cleanRepoKey,
                .Name = "Run fast test tier",
                .Description = "Runs every suite registered in the fast tier.",
                .Category = LauncherCategory.Tests,
                .CommandLine = $"pwsh -NoProfile -File ""{relTier}"" -Tier fast",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{relTier}"" -Tier fast",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = runTierScript,
                .SourceKind = "run-tier",
                .ResourceNeed = LauncherResourceNeed.None,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = 25
            })
        End If

        ' 6. Gradle wrapper (gradlew.bat / gradlew)
        Dim gradlewBat = Path.Combine(fullRoot, "gradlew.bat")
        Dim gradlewSh = Path.Combine(fullRoot, "gradlew")
        Dim gradleCmd = ""
        Dim gradleExe = ""
        If File.Exists(gradlewBat) Then
            gradleCmd = ".\gradlew.bat"
            gradleExe = gradlewBat
        ElseIf File.Exists(gradlewSh) Then
            gradleCmd = "./gradlew"
            gradleExe = gradlewSh
        End If
        If gradleCmd.Length > 0 Then
            Dim gradleTool = If(File.Exists(gradlewBat), "gradlew.bat", "gradlew")
            addUnique(New LauncherAction With {
                .Id = "gradle:compileDebugSources",
                .RepoKey = cleanRepoKey,
                .Name = "Gradle compileDebugSources",
                .Description = "Fast debug source compilation check.",
                .Category = LauncherCategory.FastChecks,
                .CommandLine = $"{gradleCmd} compileDebugSources",
                .Executable = gradleExe,
                .Arguments = "compileDebugSources",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = gradleExe,
                .SourceKind = "gradle",
                .ResourceNeed = LauncherResourceNeed.Build,
                .Flavor = meta.DefaultAndroidFlavor,
                .RequiredTools = New List(Of String) From {gradleTool},
                .SortOrder = 35
            })
            addUnique(New LauncherAction With {
                .Id = "gradle:assembleDebug",
                .RepoKey = cleanRepoKey,
                .Name = "Gradle assembleDebug",
                .Description = "Builds debug APK(s) with the project Gradle wrapper.",
                .Category = LauncherCategory.Build,
                .CommandLine = $"{gradleCmd} assembleDebug",
                .Executable = gradleExe,
                .Arguments = "assembleDebug",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = gradleExe,
                .SourceKind = "gradle",
                .ResourceNeed = LauncherResourceNeed.Build,
                .Flavor = meta.DefaultAndroidFlavor,
                .RequiredTools = New List(Of String) From {gradleTool},
                .SortOrder = 35
            })
            addUnique(New LauncherAction With {
                .Id = "gradle:testDebugUnitTest",
                .RepoKey = cleanRepoKey,
                .Name = "Gradle testDebugUnitTest",
                .Description = "Runs JVM debug unit tests.",
                .Category = LauncherCategory.Tests,
                .CommandLine = $"{gradleCmd} testDebugUnitTest",
                .Executable = gradleExe,
                .Arguments = "testDebugUnitTest",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = gradleExe,
                .SourceKind = "gradle",
                .ResourceNeed = LauncherResourceNeed.Build,
                .Flavor = meta.DefaultAndroidFlavor,
                .RequiredTools = New List(Of String) From {gradleTool},
                .SortOrder = 35
            })
        End If

        ' 7. .NET solution and project files (.sln, .slnx, .csproj, .vbproj)
        Dim dotnetFiles = CollectListedFiles(listings, fullRoot, fullRoot, {"*.sln", "*.slnx", "*.csproj", "*.vbproj"})
        If Directory.Exists(srcDir) Then
            dotnetFiles.AddRange(CollectListedFiles(listings, fullRoot, srcDir, {"*.csproj", "*.vbproj"}))
        End If
        Dim cleanDotnet = dotnetFiles.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(Function(p) p, StringComparer.OrdinalIgnoreCase).ToList()
        Dim primarySln = cleanDotnet.FirstOrDefault(Function(p) p.EndsWith(".sln", StringComparison.OrdinalIgnoreCase) OrElse p.EndsWith(".slnx", StringComparison.OrdinalIgnoreCase))
        Dim buildTargets As New List(Of String)()
        If Not String.IsNullOrEmpty(primarySln) Then
            buildTargets.Add(primarySln)
        Else
            buildTargets.AddRange(cleanDotnet)
        End If
        For Each target In buildTargets
            Dim relTarget = Path.GetRelativePath(fullRoot, target).Replace("\"c, "/"c)
            addUnique(New LauncherAction With {
                .Id = "dotnet-build:" & relTarget,
                .RepoKey = cleanRepoKey,
                .Name = $"dotnet build {Path.GetFileName(target)}",
                .Description = $"Builds {relTarget} using the .NET SDK.",
                .Category = LauncherCategory.Build,
                .CommandLine = $"dotnet build ""{relTarget}""",
                .Executable = "dotnet",
                .Arguments = $"build ""{relTarget}""",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = target,
                .SourceKind = "dotnet",
                .ResourceNeed = LauncherResourceNeed.Build,
                .RequiredTools = New List(Of String) From {"dotnet"},
                .SortOrder = 40
            })
            addUnique(New LauncherAction With {
                .Id = "dotnet-test:" & relTarget,
                .RepoKey = cleanRepoKey,
                .Name = $"dotnet test {Path.GetFileName(target)}",
                .Description = $"Runs .NET tests for {relTarget}.",
                .Category = LauncherCategory.Tests,
                .CommandLine = $"dotnet test ""{relTarget}""",
                .Executable = "dotnet",
                .Arguments = $"test ""{relTarget}""",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = target,
                .SourceKind = "dotnet",
                .ResourceNeed = LauncherResourceNeed.Build,
                .RequiredTools = New List(Of String) From {"dotnet"},
                .SortOrder = 40
            })
        Next
        If meta.IsWindowsDesktopProject Then
            Dim appProj = cleanDotnet.FirstOrDefault(Function(p) (p.EndsWith(".csproj", StringComparison.OrdinalIgnoreCase) OrElse p.EndsWith(".vbproj", StringComparison.OrdinalIgnoreCase)) AndAlso p.IndexOf("test", StringComparison.OrdinalIgnoreCase) < 0)
            If Not String.IsNullOrEmpty(appProj) Then
                Dim relProj = Path.GetRelativePath(fullRoot, appProj).Replace("\"c, "/"c)
                addUnique(New LauncherAction With {
                    .Id = "dotnet-run:" & relProj,
                    .RepoKey = cleanRepoKey,
                    .Name = $"Run {Path.GetFileNameWithoutExtension(appProj)}",
                    .Description = $"Launches the desktop project {relProj}.",
                    .Category = LauncherCategory.RunDesktopApp,
                    .CommandLine = $"dotnet run --project ""{relProj}""",
                    .Executable = "dotnet",
                    .Arguments = $"run --project ""{relProj}""",
                    .WorkingDirectory = fullRoot,
                    .ScriptFilePath = appProj,
                    .SourceKind = "dotnet",
                    .ResourceNeed = LauncherResourceNeed.None,
                    .RequiredTools = New List(Of String) From {"dotnet"},
                    .SortOrder = 30
                })
            End If
        End If

        ' 8. package.json scripts (filtering _-prefixed helpers and npm lifecycle hooks)
        Dim packageJsonPath = Path.Combine(fullRoot, "package.json")
        If File.Exists(packageJsonPath) Then
            AddPackageJsonScripts(packageJsonPath, fullRoot, cleanRepoKey, meta, addUnique)
        End If

        ' 9. build-deliver.ps1 (for deliverable projects)
        Dim buildDeliverScript = Path.Combine(effectiveHarnessRoot, "portfolio", "build-deliver.ps1")
        If meta.IsDeliverableProject AndAlso cleanRepoKey.Length > 0 AndAlso File.Exists(buildDeliverScript) Then
            addUnique(New LauncherAction With {
                .Id = "harness:build-deliver",
                .RepoKey = cleanRepoKey,
                .Name = "Deliver Build to Phone",
                .Description = $"Runs build-deliver.ps1 for {cleanRepoKey} and copies artifacts to the delivery folder.",
                .Category = LauncherCategory.DeliverToPhone,
                .CommandLine = $"pwsh -NoProfile -File ""{buildDeliverScript}"" -Project ""{cleanRepoKey}""",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{buildDeliverScript}"" -Project ""{cleanRepoKey}""",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = buildDeliverScript,
                .SourceKind = "harness-deliver",
                .ResourceNeed = LauncherResourceNeed.Build,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = 20
            })
        End If

        ' 10. android-device.ps1 (for Android projects)
        Dim androidDeviceScript = Path.Combine(effectiveHarnessRoot, "devices", "android-device.ps1")
        If meta.IsAndroidProject AndAlso File.Exists(androidDeviceScript) Then
            addUnique(New LauncherAction With {
                .Id = "harness:android-devices",
                .RepoKey = cleanRepoKey,
                .Name = "List Android devices & emulators",
                .Description = "Lists connected phones, watches, emulators, and lease state.",
                .Category = LauncherCategory.AndroidInstallLaunch,
                .CommandLine = $"pwsh -NoProfile -File ""{androidDeviceScript}"" -Verb devices",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{androidDeviceScript}"" -Verb devices",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = androidDeviceScript,
                .SourceKind = "harness-android",
                .ResourceNeed = LauncherResourceNeed.None,
                .RequiredTools = New List(Of String) From {"pwsh", "adb"},
                .SortOrder = 20
            })
            addUnique(New LauncherAction With {
                .Id = "harness:android-start",
                .RepoKey = cleanRepoKey,
                .Name = "Launch app on Android/Emulator",
                .Description = "Starts the project app on a connected Android device or emulator via android-device.ps1.",
                .Category = LauncherCategory.AndroidInstallLaunch,
                .CommandLine = $"pwsh -NoProfile -File ""{androidDeviceScript}"" -Verb start",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{androidDeviceScript}"" -Verb start",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = androidDeviceScript,
                .SourceKind = "harness-android",
                .ResourceNeed = LauncherResourceNeed.Emulator,
                .Flavor = meta.DefaultAndroidFlavor,
                .RequiredTools = New List(Of String) From {"pwsh", "adb"},
                .SortOrder = 30
            })
        End If

        ' 11. windows-stage.ps1 (for Windows desktop projects)
        Dim windowsStageScript = Path.Combine(effectiveHarnessRoot, "devices", "windows-stage.ps1")
        If meta.IsWindowsDesktopProject AndAlso File.Exists(windowsStageScript) Then
            addUnique(New LauncherAction With {
                .Id = "harness:windows-stage-check",
                .RepoKey = cleanRepoKey,
                .Name = "Check Windows stage status",
                .Description = "Checks stage reachability, signed-in session, resolution, and lease state.",
                .Category = LauncherCategory.WindowsStage,
                .CommandLine = $"pwsh -NoProfile -File ""{windowsStageScript}"" -Verb check",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{windowsStageScript}"" -Verb check",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = windowsStageScript,
                .SourceKind = "harness-stage",
                .ResourceNeed = LauncherResourceNeed.None,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = 20
            })
            addUnique(New LauncherAction With {
                .Id = "harness:windows-stage-run",
                .RepoKey = cleanRepoKey,
                .Name = "Run UI check on Windows stage",
                .Description = "Runs visual UI checks in the stage desktop session via windows-stage.ps1.",
                .Category = LauncherCategory.WindowsStage,
                .CommandLine = $"pwsh -NoProfile -File ""{windowsStageScript}"" -Verb run",
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{windowsStageScript}"" -Verb run",
                .WorkingDirectory = fullRoot,
                .ScriptFilePath = windowsStageScript,
                .SourceKind = "harness-stage",
                .ResourceNeed = LauncherResourceNeed.Stage,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = 30
            })
        End If

        Return results _
            .OrderBy(Function(a) CInt(a.Category)) _
            .ThenBy(Function(a) a.SortOrder) _
            .ThenBy(Function(a) a.Name, StringComparer.OrdinalIgnoreCase) _
            .ToList()
    End Function

    Private Shared Sub AddPowerShellScripts(
        listings As Dictionary(Of String, String()),
        repoRoot As String,
        searchDir As String,
        patterns As String(),
        repoKey As String,
        sourceKind As String,
        meta As LauncherProjectMetadata,
        addUnique As Action(Of LauncherAction),
        categorySelector As Func(Of String, LauncherCategory),
        defaultNeed As LauncherResourceNeed,
        sortOrder As Integer)

        Dim files = CollectListedFiles(listings, repoRoot, searchDir, patterns)
        For Each scriptPath In files.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(Function(p) p, StringComparer.OrdinalIgnoreCase)
            If Not scriptPath.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase) Then Continue For
            Dim relPath = Path.GetRelativePath(repoRoot, scriptPath).Replace("\"c, "/"c)
            If IsInternalHelperPath(relPath) Then Continue For
            Dim cmdText = $"pwsh -NoProfile -File ""{relPath}"""
            Dim cat = categorySelector(relPath)
            Dim resNeed = InferResourceNeed(cat, relPath, cmdText)
            If resNeed = LauncherResourceNeed.None Then resNeed = defaultNeed
            addUnique(New LauncherAction With {
                .Id = "script:" & relPath,
                .RepoKey = repoKey,
                .Name = relPath,
                .Description = $"Discovered PowerShell script: {relPath}.",
                .Category = cat,
                .CommandLine = cmdText,
                .Executable = "pwsh",
                .Arguments = $"-NoProfile -File ""{relPath}""",
                .WorkingDirectory = repoRoot,
                .ScriptFilePath = scriptPath,
                .SourceKind = sourceKind,
                .ResourceNeed = resNeed,
                .RequiredTools = New List(Of String) From {"pwsh"},
                .SortOrder = sortOrder
            })
        Next
    End Sub

    Private Shared Sub AddPackageJsonScripts(
        packageJsonPath As String,
        fullRoot As String,
        repoKey As String,
        meta As LauncherProjectMetadata,
        addUnique As Action(Of LauncherAction))

        Try
            Dim raw = FileDoCli.ReadAllText(packageJsonPath)
            Using doc = JsonDocument.Parse(raw)
                Dim scriptsEl As JsonElement
                If doc.RootElement.ValueKind <> JsonValueKind.Object OrElse
                   Not doc.RootElement.TryGetProperty("scripts", scriptsEl) OrElse
                   scriptsEl.ValueKind <> JsonValueKind.Object Then
                    Return
                End If

                For Each prop In scriptsEl.EnumerateObject()
                    Dim scriptName = If(prop.Name, "").Trim()
                    If scriptName.Length = 0 Then Continue For
                    If scriptName.StartsWith("_", StringComparison.Ordinal) Then Continue For
                    If NpmLifecycleScripts.Contains(scriptName) Then Continue For
                    If prop.Value.ValueKind <> JsonValueKind.String Then Continue For
                    Dim scriptBody = If(prop.Value.GetString(), "").Trim()
                    If scriptBody.Length = 0 Then Continue For

                    Dim cat = ClassifyCommandCategory(scriptName, scriptBody, meta)
                    Dim cmdText = $"npm run {scriptName}"
                    addUnique(New LauncherAction With {
                        .Id = "npm:" & scriptName,
                        .RepoKey = repoKey,
                        .Name = $"npm run {scriptName}",
                        .Description = $"package.json script: {scriptBody}",
                        .Category = cat,
                        .CommandLine = cmdText,
                        .Executable = "npm",
                        .Arguments = $"run {scriptName}",
                        .WorkingDirectory = fullRoot,
                        .ScriptFilePath = packageJsonPath,
                        .SourceKind = "npm-script",
                        .ResourceNeed = If(cat = LauncherCategory.Build, LauncherResourceNeed.Build, LauncherResourceNeed.None),
                        .RequiredTools = New List(Of String) From {"node", "npm"},
                        .SortOrder = 50
                    })
                Next
            End Using
        Catch
        End Try
    End Sub

    Private Shared Function CollectListedFiles(
        listings As Dictionary(Of String, String()),
        repoRoot As String,
        searchDir As String,
        patterns As String()) As List(Of String)

        Dim found As New List(Of String)()
        If listings Is Nothing OrElse patterns Is Nothing Then Return found
        For Each pat In patterns
            Dim key = FileDoCli.BatchKey(searchDir, pat)
            Dim files As String() = Nothing
            If listings.TryGetValue(key, files) AndAlso files IsNot Nothing Then
                For Each f In files
                    If String.IsNullOrWhiteSpace(f) Then Continue For
                    Dim rel = Path.GetRelativePath(repoRoot, f).Replace("\"c, "/"c)
                    If IsInternalHelperPath(rel) Then Continue For
                    found.Add(f)
                Next
            End If
        Next
        Return found
    End Function

    Private Shared Function HasNonHelperMatches(
        listings As Dictionary(Of String, String()),
        repoRoot As String,
        searchDir As String,
        patterns As String()) As Boolean
        Return CollectListedFiles(listings, repoRoot, searchDir, patterns).Count > 0
    End Function

    Private Shared Sub ApplySafetyClassification(act As LauncherAction)
        LauncherSafetyClassifier.ApplyToAction(act)
    End Sub

    Private Shared Function InferResourceNeed(cat As LauncherCategory, name As String, commandLine As String) As LauncherResourceNeed
        If cat = LauncherCategory.Build OrElse cat = LauncherCategory.DeliverToPhone Then Return LauncherResourceNeed.Build
        If cat = LauncherCategory.AndroidInstallLaunch AndAlso (If(commandLine, "").IndexOf("start", StringComparison.OrdinalIgnoreCase) >= 0 OrElse If(name, "").IndexOf("launch", StringComparison.OrdinalIgnoreCase) >= 0) Then
            Return LauncherResourceNeed.Emulator
        End If
        If cat = LauncherCategory.WindowsStage AndAlso If(commandLine, "").IndexOf("run", StringComparison.OrdinalIgnoreCase) >= 0 Then
            Return LauncherResourceNeed.Stage
        End If
        Return LauncherResourceNeed.None
    End Function

    Private Shared Function InferRequiredTools(commandLine As String) As List(Of String)
        Dim tools As New List(Of String)()
        Dim cmd = If(commandLine, "").Trim().ToLowerInvariant()
        If cmd.Length = 0 Then Return tools
        If cmd.Contains("pwsh") OrElse cmd.Contains(".ps1") Then tools.Add("pwsh")
        If cmd.Contains("dotnet") Then tools.Add("dotnet")
        If cmd.Contains("gradlew") Then tools.Add("gradlew.bat")
        If cmd.Contains("adb") OrElse cmd.Contains("android-device") Then tools.Add("adb")
        If cmd.Contains("npm ") OrElse cmd.Contains("npx ") Then
            tools.Add("node")
            tools.Add("npm")
        End If
        If cmd.StartsWith("python ", StringComparison.Ordinal) OrElse cmd.Contains(" python ") OrElse cmd.EndsWith(".py", StringComparison.Ordinal) Then
            tools.Add("python")
        End If
        Return tools.Distinct(StringComparer.OrdinalIgnoreCase).ToList()
    End Function

    Private Shared Function ReadStringProp(el As JsonElement, propName As String) As String
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return ""
        If v.ValueKind = JsonValueKind.String Then Return If(v.GetString(), "").Trim()
        Return ""
    End Function

    Private Shared Sub ReadStringOrArrayProp(el As JsonElement, propName As String, target As List(Of String))
        Dim v As JsonElement
        If el.ValueKind <> JsonValueKind.Object OrElse Not el.TryGetProperty(propName, v) Then Return
        If v.ValueKind = JsonValueKind.String Then
            Dim item = If(v.GetString(), "").Trim()
            If item.Length > 0 AndAlso Not target.Contains(item, StringComparer.OrdinalIgnoreCase) Then
                target.Add(item)
            End If
        ElseIf v.ValueKind = JsonValueKind.Array Then
            For Each entry In v.EnumerateArray()
                If entry.ValueKind <> JsonValueKind.String Then Continue For
                Dim item = If(entry.GetString(), "").Trim()
                If item.Length > 0 AndAlso Not target.Contains(item, StringComparer.OrdinalIgnoreCase) Then
                    target.Add(item)
                End If
            Next
        End If
    End Sub
End Class
