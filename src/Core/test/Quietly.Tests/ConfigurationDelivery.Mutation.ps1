#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietConfigurationDeliveryEngine {
    <#
    .SYNOPSIS
    Executes the compiled baseline and bounded source mutants using owned source copies.
    .PARAMETER WorkspaceRoot
    Built monorepo.
    .PARAMETER RunDirectory
    Owned output directory.
    .PARAMETER Mutation
    Enables the targeted source catalogue.
    .PARAMETER OnProgress
    Shared visible-monitor callback.
    .PARAMETER MutationName
    Optional exact mutant names for a targeted development campaign; the report records partial catalogue coverage.
    #>
    param([string]$WorkspaceRoot,[string]$RunDirectory,[switch]$Mutation,[scriptblock]$OnProgress,[string[]]$MutationName=@())
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    $native=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/resources/runtime/runtimes/'+[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier+'/native')
    $yaml=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/resources/yaml/YamlDotNet.dll')
    $runCases={
        param($assembly,[string]$caseName)
        # The last stderr lines say why a process that crashes before its report ended, such as an unhandled exception.
        $capture=@{Report=$null;Stderr=[Collections.Generic.Queue[string]]::new()}
        $arguments=@($assembly,$native,'--configuration-delivery-only',$yaml)
        if($caseName){$arguments+=@('--case',$caseName)}
        # A complete run took 35 to 50 s on hosted win-x64 runners (run 51382292740): the disk-bound SQLite writer case alone
        # took 4.7 s on one and 13 s on another, so 60 s timed out healthy runs. The budget keeps more than three times the fast run.
        $execution=Invoke-CiProcess -FilePath dotnet -ArgumentList $arguments -TimeoutSeconds 180 -State $capture -OnOutput {
            param($line,$state)
            if($line.Stream -eq 'stdout' -and $line.Text.StartsWith('{"Passed":')){$state.Report=$line.Text|ConvertFrom-Json}
            elseif($line.Stream -eq 'stderr'){$state.Stderr.Enqueue($line.Text);if($state.Stderr.Count -gt 20){[void]$state.Stderr.Dequeue()}}
        }
        return [pscustomobject]@{Execution=$execution;Report=$capture.Report;Stderr=@($capture.Stderr)}
    }
    $baseline=& $runCases ([IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/lib/engine-tests/Quietly.Engine.Tests.dll'))
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'compiled-baseline.json')) $baseline
    if($baseline.Execution.Outcome -ne 'Success' -or !$baseline.Report -or $baseline.Report.Failed){
        $reason=@(@($baseline.Report?.Cases|Where-Object State -eq 'Failed'|ForEach-Object {$_.Name+': '+$_.Error})+@($baseline.Stderr|Where-Object {$_.Trim()}))|Select-Object -First 3
        throw ('ConfigurationDeliveryEngineBaselineFailed: outcome='+$baseline.Execution.Outcome+'; exit='+$baseline.Execution.ExitCode+$(if($reason){'; reason: '+($reason -join ' | ')}))
    }
    $outcomes=[Collections.Generic.List[object]]::new();$passed=$baseline.Report.Passed;$failed=0;$catalogueCount=0
    if($Mutation){
        # Hosted mutants use the assertion that observes the altered behavior in isolation.
        $sqlitePreparation='SQLite preparation is nonblocking serialized once and drained before disposal'
        $sqliteWriteCoordination='SQLite write coordination normalizes paths, isolates databases and releases idle registrations'
        $emitIdentity='property: Emit preserves Type and arbitrary Data references without inspecting payloads'
        $maxLinesPolicy='-MaxLines without -UI and a non-positive -MaxLines are both rejected before any Ui surface is constructed'
        $invocationModePolicy='invocation modes resolve prompt and explicit overrides independently of execution'
        $moduleIdentity='generated calls preserve imported module identity and reject malformed names'
        $catalogue=@(
            @{Name='yaml-size-limit';File='ConfigurationYaml.cs';From='if (count > 65536)';To='if (false)'},
            @{Name='yaml-inert-tags';File='ConfigurationYaml.cs';From='if (value != null && value.GetType().GetProperty("IsEmpty")?.GetValue(value) is false)';To='if (false)'},
            @{Name='delivery-initial-profile';File='MeasurementStore.cs';From='ON CONFLICT(id) DO NOTHING';To='ON CONFLICT(id) DO UPDATE SET payload=excluded.payload'},
            @{Name='token-conflict-transaction';File='MeasurementStore.cs';From='if ((long)stored["output_tokens"] != token.OutputTokens)';To='if (false)'},
            @{Name='sqlite-writer-reuse';File='MeasurementStore.cs';From='if (writer is not null) return writer;';To='writer?.Dispose(); writer = null;';Case=$sqlitePreparation},
            @{Name='sqlite-prepare-queue';File='MeasurementStore.cs';From='_ = Writer();';To=';';Case=$sqlitePreparation},
            @{Name='sqlite-write-gate-exclusion';File='MeasurementWriteGate.cs';From='new(1, 1)';To='new(2, 2)';Case=$sqliteWriteCoordination},
            @{Name='sqlite-write-gate-path';File='MeasurementWriteGate.cs';From='string key = Path.GetFullPath(path);';To='string key = path;';Case=$sqliteWriteCoordination},
            @{Name='sqlite-write-gate-cleanup';File='MeasurementWriteGate.cs';From='entries.Remove(key);';To='_ = entries.ContainsKey(key);';Case=$sqliteWriteCoordination},
            @{Name='sqlite-store-write-gate';File='MeasurementStore.cs';From='write ? await MeasurementWriteGate.EnterAsync(path) : null';To='false ? await MeasurementWriteGate.EnterAsync(path) : null';Case='SQLite stores await shared writer ownership before opening a contending connection'},
            @{Name='sqlite-initialization-retry';File='MeasurementStore.cs';From='initializationError?.Throw();';To=';';Case='SQLite preparation failure is observed by saves without reopening or killing reads'},
            @{Name='sqlite-worker-disposal';File='MeasurementStore.cs';From='finally { writer?.Dispose(); }';To='finally { }';Case=$sqlitePreparation},
            @{Name='sqlite-cache-bound';File='SqliteNative.cs';From='statements.Count < statementCapacity';To='statementCapacity > 0';Case='SQLite statement cache is bounded and connection disposal releases every handle'},
            @{Name='sqlite-start-policy';File='LocalMetadataRequest.cs';From='InputPath, PrepareMeasurements).Validated()';To='InputPath, false).Validated()';Case='SQLite preparation flag has identical direct and wire defaults and rejects malformed types'},
            @{Name='configuration-budget-range';File='ConfigurationSchema.cs';From='|| number < rule.Min ||';To='|| false ||'},
            @{Name='delivery-receipt-dedup';File='Cmdlets/DeliveryCommands.cs';From='bool already = receipts.ContainsKey(fingerprint);';To='bool already = false;'},
            @{Name='delivery-token-count';File='Cmdlets/DeliveryCommands.cs';From='(long)count(text)';To='0L'},
            @{Name='delivery-reduction-bytes';File='Cmdlets/DeliveryCommands.cs';From='MeasurementTelemetry.Reduction(sources is IDictionary sourceMap ? sourceMap.Values : (IEnumerable)(sources ?? Array.Empty<object>()), completeness!, size, MetadataAdapter.Instance)';To='(long?)0L'},
            @{Name='delivery-surrogate-guard';File='QuietProjection.cs';From='char.IsHighSurrogate(text[limit - 1])';To='false'},
            @{Name='delivery-dictionary-bound';File='QuietProjection.cs';From='if (count++ >= maxItems) { state.Omitted += map.Count - maxItems; break; }';To='if (false) { }'},
            @{Name='script-escape-ascii-only';File='Cmdlets/ScriptCommands.cs';From='CodeGeneration.EscapeSingleQuotedStringContent(text)';To='text.Replace("''", "''''")'},
            @{Name='script-escape-none';File='Cmdlets/ScriptCommands.cs';From='CodeGeneration.EscapeSingleQuotedStringContent(text)';To='text'},
            @{Name='script-cycle-guard';File='Cmdlets/ScriptCommands.cs';From='if (ReferenceEquals(ancestor, value)) throw';To='if (false) throw'},
            @{Name='script-character-budget';File='Cmdlets/ScriptCommands.cs';From='budget.Characters > MaximumCharacters';To='false'},
            @{Name='script-node-budget';File='Cmdlets/ScriptCommands.cs';From='depth > MaximumDepth || budget.Nodes > MaximumNodes';To='depth > MaximumDepth'},
            @{Name='script-no-overwrite';File='Cmdlets/ScriptCommands.cs';From='if (File.Exists(path) || Directory.Exists(path)) throw';To='if (false) throw'},
            @{Name='script-link-rejected';File='Cmdlets/ScriptCommands.cs';From='if (PathGuard.HasLinkedAncestor(path)) throw new InvalidOperationException("QuietScriptLinkRejected");';To=''},
            @{Name='pathguard-reparse-bit';File='PathGuard.cs';From='(found & FileAttributes.ReparsePoint) != 0';To='false'},
            @{Name='input-path-link-rejected';File='Cmdlets/RuntimeExecution.cs';From='if (PathGuard.HasLinkedAncestor(inputPath)) throw new InvalidOperationException("QuietInputPathLinkRejected");';To=''},
            @{Name='script-callback-required';File='Cmdlets/ScriptCommands.cs';From='if (!QuietRuntime.HasAnalysisCallback(request)) throw new InvalidOperationException("QuietScriptCallbackRequired");';To=''},
            @{Name='script-recall-options';File='Cmdlets/ScriptCommands.cs';From='new("Recall|^(SaveRecall';To='new("^(SaveRecall'},
            @{Name='factory-isolation';File='Cmdlets/InvocationCommands.cs';From='var copy = (Hashtable)request.Clone();';To='var copy = request;'},
            @{Name='factory-cardinality';File='Cmdlets/InvocationCommands.cs';From='if (values.Count != 1) throw';To='if (false) throw'},
            @{Name='replay-partial-guard';File='Cmdlets/RecallReplayCommands.cs';From='if (!capture.CaptureComplete && !options.AllowPartial) throw';To='if (false) throw'},
            @{Name='replay-callback-required';File='Cmdlets/RecallReplayCommands.cs';From='if (!QuietRuntime.HasAnalysisCallback(request)) throw new InvalidOperationException("RecallAnalysisCallbackRequired");';To=''},
            @{Name='replay-gap-reset';File='Cmdlets/RecallReplayCommands.cs';From='if (evt.ObservedOffset != cursor)';To='if (false)'},
            @{Name='replay-tail-reset';File='Cmdlets/RecallReplayCommands.cs';From='if (cursor == capture.ReceivedBytes) runtime.CompleteStreams();';To='runtime.CompleteStreams();'},
            @{Name='replay-depth-restore';File='Cmdlets/RecallReplayCommands.cs';From='QuietCallState.RecallDepth--;';To=';'},
            @{Name='replay-projection';File='Cmdlets/RecallReplayCommands.cs';From='if (options.Projection is not null) request["Projection"] = options.Projection;';To='if (false) request["Projection"] = options.Projection;'},
            @{Name='replay-delimiter-clear';File='Cmdlets/RecallReplayCommands.cs';From='if (string.IsNullOrEmpty(options.RecordDelimiter)) request.Remove("RecordDelimiter"); else';To='if (false) request.Remove("RecordDelimiter"); else'},
            @{Name='replay-budget-range';File='Cmdlets/RecallReplayCommands.cs';From='parsed < 1 || parsed > int.MaxValue';To='parsed > int.MaxValue'},
            @{Name='replay-source-completeness';File='Cmdlets/RecallReplayCommands.cs';From='["Source"] = capture.SourceComplete && capture.CaptureComplete && readComplete';To='["Source"] = capture.SourceComplete && readComplete'},
            @{Name='replay-routing';File='Cmdlets/InvocationCommands.cs';From='if (Request.ContainsKey("RecallId"))';To='if (Request.ContainsKey("IgnoredRecallId"))'},
            @{Name='gain-from-overrides-days';File='Cmdlets/GainCommands.cs';From='if (lower is null && days is { } length)';To='if (days is { } length)'},
            @{Name='gain-days-end';File='Cmdlets/GainCommands.cs';From='upper ??= now;';To='upper = now;'},
            @{Name='gain-formats-exclusive';File='Cmdlets/GainCommands.cs';From='+ (AsJson ? 1 : 0) > 1)';To='+ (AsJson ? 1 : 0) > 2)'},
            @{Name='gain-compress-requires-json';File='Cmdlets/GainCommands.cs';From='bound.ContainsKey("Compress") && !AsJson';To='false'},
            @{Name='gain-time-range';File='Cmdlets/GainCommands.cs';From='low >= high';To='low > high'},
            @{Name='gain-unbounded-lower';File='Cmdlets/GainCommands.cs';From='?? MinimumMilliseconds';To='?? 0L'},
            @{Name='gain-poll-action';File='Cmdlets/GainCommands.cs';From='["Action"] = "gain-poll"';To='["Action"] = "gain-next"'},
            @{Name='gain-release-completed';File='Cmdlets/GainCommands.cs';From='{ reportId = null; break; }';To='{ break; }'},
            @{Name='gain-release-lost';File='Cmdlets/GainCommands.cs';From='reportId = next;';To='_ = next;'},
            @{Name='gain-first-report';File='Cmdlets/GainCommands.cs';From='report ??= Members.Get(response, "Report");';To='report = Members.Get(response, "Report");'},
            @{Name='gain-empty-session';File='Cmdlets/GainCommands.cs';From='!string.IsNullOrEmpty(SessionId)';To='SessionId is not null'},
            @{Name='gain-yaml-array';File='Cmdlets/GainCommands.cs';From='items[index] = YamlGraph(array.GetValue(index));';To='items[index] = array.GetValue(index);'},
            @{Name='scrub-confirmed';File='Cmdlets/GainCommands.cs';From='["Confirmed"] = true';To='["Confirmed"] = false'},
            @{Name='scrub-whatif';File='Cmdlets/GainCommands.cs';From='if (ShouldProcess(database, ';To='if (true || ShouldProcess(database, '},
            @{Name='agent-ref-start-count';File='Agents/AgentReferenceBlock.cs';From='startCount != 1 ||';To='false ||'},
            @{Name='agent-ref-end-count';File='Agents/AgentReferenceBlock.cs';From='endCount != 1 ||';To='false ||'},
            @{Name='agent-ref-order';File='Agents/AgentReferenceBlock.cs';From=' || end < start + Begin.Length';To=''},
            @{Name='agent-ref-tail-lost';File='Agents/AgentReferenceBlock.cs';From='text.AsSpan(end + End.Length)';To='""'},
            @{Name='agent-ref-injection';File='Agents/AgentReferenceBlock.cs';From='if (UnsafeReference().IsMatch(reference)) throw new InvalidOperationException("AgentInstructionReferenceInvalid");';To=''},
            @{Name='agent-ref-backslash';File='Agents/AgentReferenceBlock.cs';From='.Replace("\\", "%5C")';To=''},
            @{Name='agent-ref-percent';File='Agents/AgentReferenceBlock.cs';From='.Replace("%", "%25")';To=''},
            @{Name='agent-ref-replace-existing';File='Agents/AgentReferenceBlock.cs';From='if (startCount == 1) return';To='if (false) return'},
            @{Name='agent-write-conflict';File='Agents/AgentDocuments.cs';From='PathKeys.Comparer.Equals(path, guarded)';To='false'},
            @{Name='agent-write-link';File='Agents/AgentDocuments.cs';From='(found & FileAttributes.ReparsePoint) != 0';To='false'},
            @{Name='agent-write-ancestor';File='Agents/AgentDocuments.cs';From='(found & FileAttributes.Directory) == 0 && current != path';To='false'},
            @{Name='agent-install-unchanged';File='Agents/AgentInstaller.cs';From='exists && content == text';To='false'},
            @{Name='agent-install-declined';File='Agents/AgentInstaller.cs';From='else if (declined) status';To='else if (false) status'},
            @{Name='agent-install-bom-strict';File='StrictUtf8.cs';From='new(false, true)';To='new(false, false)'},
            @{Name='scaffold-no-overwrite';File='Scaffolding/ModuleScaffold.cs';From='if (Path.Exists(target) || Path.Exists(tests))';To='if (false)'},
            @{Name='scaffold-tests-name';File='Scaffolding/ModuleScaffold.cs';From='name[..^".PoSh".Length] + ".Tests.PoSh"';To='name + ".Tests"'},
            @{Name='module-session-identity';File='QuietSession.cs';From='ModuleName = moduleName;';To='ModuleName = "Quietly";';Case=$moduleIdentity},
            @{Name='module-session-validation';File='QuietSession.cs';From='if (!System.Text.RegularExpressions.Regex.IsMatch(moduleName,';To='if (false && !System.Text.RegularExpressions.Regex.IsMatch(moduleName,';Case=$moduleIdentity},
            @{Name='script-module-identity';File='Cmdlets/ScriptCommands.cs';From='Prologue.Replace("__QUIET_MODULE__", QuietSession.ModuleName, StringComparison.Ordinal)';To='Prologue.Replace("__QUIET_MODULE__", "Quietly", StringComparison.Ordinal)';Case=$moduleIdentity},
            @{Name='scaffold-module-identity';File='Scaffolding/ModuleScaffold.cs';From='[(QuietSession.ModuleName, "0.2.0")]';To='[("Quietly", "0.2.0")]'},
            @{Name='emit-events-not-recorded';File='Cmdlets/RuntimeCommands.cs';From='Events.Add(value);';To='_ = value;';Case=$emitIdentity},
            @{Name='emit-unrequested-recording';File='Cmdlets/RuntimeCommands.cs';From='if (CollectEvents) Events.Add(value);';To='Events.Add(value);';Case='property: Emit retains nothing and omits Events unless this call explicitly enables collection'},
            @{Name='emit-type-lost';File='Cmdlets/RuntimeCommands.cs';From='new PSNoteProperty("Type", kind)';To='new PSNoteProperty("Type", "Other")';Case=$emitIdentity},
            @{Name='emit-data-lost';File='Cmdlets/RuntimeCommands.cs';From='new PSNoteProperty("Data", Normalize(data))';To='new PSNoteProperty("Data", null)';Case=$emitIdentity},
            @{Name='emit-listener-not-disabled-after-failure';File='Cmdlets/RuntimeCommands.cs';From='(disabledListeners ??= []).Add(i);';To=';'},
            @{Name='emit-listener-skip-check-removed';File='Cmdlets/RuntimeCommands.cs';From='if (disabledListeners?.Contains(i) == true) continue;';To='if (false) continue;'},
            @{Name='emit-nested-inherits-listeners';File='Cmdlets/RuntimeCommands.cs';From='runtime.Listeners = request.ContainsKey("Listeners") ? QuietRuntime.NormalizeListeners(request["Listeners"]) : [];';To='runtime.Listeners = parent?.Listeners ?? (request.ContainsKey("Listeners") ? QuietRuntime.NormalizeListeners(request["Listeners"]) : []);'},
            @{Name='emit-listener-array-item-not-validated';File='Cmdlets/RuntimeCommands.cs';From='Select(item => Unwrap(item) as ScriptBlock ?? throw new InvalidOperationException("ListenerMustBeScriptBlock")).ToArray();';To='Select(item => Unwrap(item) as ScriptBlock).ToArray()!;'},
            @{Name='maxlines-requires-ui-guard-removed';File='Cmdlets/InvocationPolicy.cs';From='if (request.ContainsKey("MaxLines") && !ui) throw new InvalidOperationException("MaxLinesRequiresUI");';To=';';Case=$maxLinesPolicy},
            @{Name='maxlines-nonpositive-silently-coerced';File='Cmdlets/InvocationPolicy.cs';From='if (maxLines <= 0) throw new InvalidOperationException("MaxLinesMustBePositive");';To='maxLines = Math.Max(1, maxLines.GetValueOrDefault());';Case=$maxLinesPolicy},
            @{Name='mode-ui-override-ignored';File='Cmdlets/InvocationPolicy.cs';From='request.ContainsKey("UI") ? Flag(request, "UI")';To='request.ContainsKey("IgnoredUI") ? Flag(request, "UI")';Case=$invocationModePolicy},
            @{Name='mode-agent-object-allowed';File='Cmdlets/InvocationPolicy.cs';From='defaults.Mode == "Agent" && delivery == InvocationDelivery.Object';To='false';Case=$invocationModePolicy},
            @{
                Name='stream-callback-runs-before-output'
                File='Cmdlets/RuntimeExecution.cs'
                From='DispatchCallback("OnOutput", evt);'
                To='if (stream == "stdout") DispatchCallback("OnStdOut", evt); if (stream == "stderr") DispatchCallback("OnStdErr", evt); DispatchCallback("OnOutput", evt);'
                Case='stream callbacks receive the same event in order including the final record and skip PTY'
            },
            @{Name='ui-tail-fifo-head-not-advanced';File='Cmdlets/UiRenderer.cs';From='lane.Head = (lane.Head + 1) % lane.Tail.Length;';To='lane.Head = 0;'},
            @{Name='ui-tail-count-not-capped';File='Cmdlets/UiRenderer.cs';From='if (lane.Count < lane.Tail.Length) lane.Count++;';To='lane.Count++;'},
            @{Name='ui-lane-order-not-insertion';File='Cmdlets/UiRenderer.cs';From='laneOrder.Add(key);';To='laneOrder.Insert(0, key);'},
            @{Name='ui-format-machine-prefix-always-shown';File='Cmdlets/UiRenderer.cs';From='string machinePart = machine is { Length: > 0 } && !string.Equals(machine, laneKey, StringComparison.Ordinal) ? $"[{machine}]" : "";';To='string machinePart = machine is { Length: > 0 } ? $"[{machine}]" : "";'},
            @{Name='splat-value-options-lost';File='Cmdlets/ArgumentCommands.cs';From='request[option] = args[index];';To='request[option] = match.Success ? null : args[index];'},
            @{Name='event-delivery-not-projected';File='Cmdlets/DeliveryCommands.cs';From='["Events"] = safeEvents';To='["Events"] = null'},
            @{Name='ui-final-frame-omitted';File='Cmdlets/UiRenderer.cs';From='if (!failed) DrawFrame();';To=';'},
            @{Name='ui-viewport-height-ignored';File='Cmdlets/UiFrameLayout.cs';From='height = Math.Max(1, height);';To='height = 10000;'},
            @{Name='ui-viewport-width-ignored';File='Cmdlets/UiFrameLayout.cs';From='if (clean.GetCellWidth() <= width) return clean;';To='return clean;'},
            @{Name='ui-viewport-task-identity-lost';File='Cmdlets/UiFrameLayout.cs';From=' T:{Fit(task, width - 5 - projectWidth)}';To=' {Fit(task, width - 5 - projectWidth)}'}
        )
        $catalogueCount=$catalogue.Count
        if($MutationName.Count){
            foreach($name in $MutationName){if($name -cnotin $catalogue.Name){throw ('UnknownConfigurationDeliveryMutant: '+$name)}}
            $catalogue=@($catalogue|Where-Object {$_.Name -cin $MutationName})
        }
        foreach($mutant in $catalogue){
            if($OnProgress){& $OnProgress ('C# mutation: '+$mutant.Name) 'Running' $passed $failed}
            $directory=[IO.Path]::Combine($RunDirectory,'mutations/'+$mutant.Name)
            [void][IO.Directory]::CreateDirectory($directory)
            foreach($relative in @('src/Core/src/Quietly/engine','src/Core/test/Quietly.Tests/engine-tests','src/Core/test/Quietly.Tests/recall-tools')){
                foreach($file in Get-QuietSourceFiles ([IO.Path]::Combine($WorkspaceRoot,$relative))){
                    $destination=[IO.Path]::Combine($directory,$relative+'/'+$file.Path)
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
                    [IO.File]::Copy([IO.Path]::Combine($WorkspaceRoot,$relative+'/'+$file.Path),$destination)
                }
            }
            foreach($relative in @('global.json','Directory.Build.props','Directory.Packages.props','src/Core/src/Quietly/protocol.json')){[IO.File]::Copy([IO.Path]::Combine($WorkspaceRoot,$relative),[IO.Path]::Combine($directory,$relative))}
            $path=[IO.Path]::Combine($directory,'src/Core/src/Quietly/engine/'+$mutant.File)
            $source=[IO.File]::ReadAllTextAsync($path,[Text.Encoding]::UTF8).GetAwaiter().GetResult()
            if(([regex]::Matches($source,[regex]::Escape($mutant.From))).Count -ne 1){throw ('ConfigurationDeliveryMutationAnchorInvalid: '+$mutant.Name)}
            [void][IO.File]::WriteAllTextAsync($path,$source.Replace($mutant.From,$mutant.To),[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
            # Only the restored global package cache is available to this net11 campaign.
            # An empty explicit feed prevents an accidental HTTP fallback on a cache miss.
            $offlineFeed=[IO.Path]::Combine($directory,'offline-feed')
            [void][IO.Directory]::CreateDirectory($offlineFeed)
            $project=[IO.Path]::Combine($directory,'src/Core/test/Quietly.Tests/engine-tests/Quietly.Engine.Tests.csproj')
            # Keep intermediate paths short inside the Windows report tree. The runner loads the test DLL.
            $buildProperties=@('-p:TargetFrameworks=net11.0','-p:UseAppHost=false','--artifacts-path',([IO.Path]::Combine($directory,'artifacts')))
            $phases=[ordered]@{
                Restore=@('restore',$project,'-p:NuGetAudit=false','--source',$offlineFeed,'--nologo')+$buildProperties
                # A mutant may leave code unreachable (CS0162). The cases judge it, not the compiler, so only this build relaxes
                # the TreatWarningsAsErrors of the copied Directory.Build.props.
                Build=@('build',$project,'--no-restore','-f','net11.0','-c','Release','-o',([IO.Path]::Combine($directory,'out')),'--nologo','-p:TreatWarningsAsErrors=false')+$buildProperties
            }
            foreach($phase in $phases.Keys){
                $diagnostics=[Collections.Generic.Queue[string]]::new()
                $build=Invoke-CiProcess -FilePath dotnet -ArgumentList $phases[$phase] -WorkingDirectory $directory -TimeoutSeconds 120 -State $diagnostics -OnOutput {
                    param($line,$tail)
                    Write-Host $line.Text
                    if($tail.Count -ge 12){$null=$tail.Dequeue()}
                    $tail.Enqueue($line.Text.Substring(0,[Math]::Min(1024,$line.Text.Length)))
                }
                Write-WorkspaceJson ([IO.Path]::Combine($directory,($phase.ToLowerInvariant()+'.json'))) @{Phase=$phase;Execution=$build;Diagnostics=$diagnostics.ToArray();Offline=$true}
                if($build.Outcome -ne 'Success'){
                    Write-WorkspaceJson ([IO.Path]::Combine($directory,'result.json')) @{Name=$mutant.Name;State='InfrastructureFailure';Phase=$phase;Execution=$build;Diagnostics=$diagnostics.ToArray()}
                    throw ('ConfigurationDeliveryMutantInfrastructureFailure: '+$mutant.Name+'; phase='+$phase+'; outcome='+$build.Outcome+'; exit='+$build.ExitCode+'; '+($diagnostics.ToArray() -join ' | '))
                }
            }
            $caseName=$mutant['Case']
            $run=& $runCases ([IO.Path]::Combine($directory,'out','Quietly.Engine.Tests.dll')) $caseName
            $complete=$run.Report -and !$run.Report.Incomplete
            if($caseName -and $complete){
                $cases=@($run.Report.Cases)
                $complete=$run.Report.Partial -and $cases.Count -eq 1 -and $cases[0].Name -ceq $caseName -and
                    ($run.Report.Passed+$run.Report.Failed) -eq 1
            }
            $outcome=if($complete -and $run.Execution.Outcome -eq 'Failed' -and $run.Report.Failed -gt 0){'Killed'}
                elseif($complete -and $run.Execution.Outcome -eq 'Success' -and !$run.Report.Failed){'Survived'}
                else{'InfrastructureFailure'}
            $result=@{Name=$mutant.Name;State=$outcome;SelectedCase=$caseName;Run=$run;SourceSHA256=(Get-FileHash $path -Algorithm SHA256).Hash}
            Write-WorkspaceJson ([IO.Path]::Combine($directory,'result.json')) $result;$outcomes.Add($result)
            if($outcome -eq 'InfrastructureFailure'){
                throw ('ConfigurationDeliveryMutantInfrastructureFailure: '+$mutant.Name+'; phase=Run; outcome='+$run.Execution.Outcome+'; exit='+$run.Execution.ExitCode)
            }
            if($outcome -eq 'Killed'){$passed++}else{$failed++}
        }
    }
    return [pscustomobject]@{Passed=$passed;Failed=$failed;Baseline=$baseline.Report;CatalogueCount=$catalogueCount;FullCatalogue=([bool]$Mutation -and !$MutationName.Count);Mutations=$outcomes.ToArray()}
}
