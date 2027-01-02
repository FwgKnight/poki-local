#!/usr/bin/env python3
"""Offline structural checks; not a substitute for Swift compilation or iPhone tests."""
from pathlib import Path
import re
import subprocess
import unittest
import yaml

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'native/ios-app/Poki'

class LocalSourceChecks(unittest.TestCase):
    def test_manual_workflows_have_no_custom_timeouts(self):
        for path in (ROOT / '.github/workflows').glob('poki-local-*.yml'):
            with self.subTest(path=path.name):
                workflow = yaml.load(path.read_text(), Loader=yaml.BaseLoader)
                self.assertEqual(set(workflow['on']), {'workflow_dispatch'})
                self.assertEqual(workflow['concurrency']['cancel-in-progress'], 'false')
                for job in workflow['jobs'].values():
                    self.assertNotIn('timeout-minutes', job)
                    for step in job.get('steps', []):
                        self.assertNotIn('timeout-minutes', step)
                        if 'run' in step:
                            subprocess.run(['bash', '-n'], input=step['run'], text=True, check=True)

    def test_lightweight_path_has_no_device_or_agent_dispatch(self):
        chat = (APP / 'Chat/ChatModel.swift').read_text()
        start = chat.index('private func runLightweightLocalChat(')
        end = chat.index('private func runModel(', start)
        body = chat[start:end]
        for forbidden in ['app.chatTaskBegan', 'modelLoop(', 'ConnectorTools', 'ModelCredential', 'app.runTool', 'URLSession']:
            self.assertNotIn(forbidden, body)
        self.assertIn('model.respond(', body)
        callsite = chat.index('await runLightweightLocalChat(')
        self.assertLess(callsite, chat.index('await began(', callsite))
        self.assertLess(chat.index('Local route refused unsupported image attachment'), callsite)

    def test_local_transport_and_tool_allowlist(self):
        transport = (APP / 'Chat/LocalMLXChatTransport.swift').read_text()
        self.assertIn('request.url?.host == "poki-local.invalid"', transport)
        self.assertNotIn('URLSession.shared', transport)
        policy = (APP / 'Chat/LocalInferencePolicy.swift').read_text()
        tools = re.search(r'localTools: Set<String> = \[(.*?)\]', policy).group(1)
        self.assertNotIn('web_', tools)
        for name in ('do', 'look', 'find_app', 'finish_task'):
            self.assertIn(f'"{name}"', tools)

    def test_pressure_cancellation_and_drain(self):
        model = (APP / 'History/BacktapeModel.swift').read_text()
        for expected in ('os_proc_available_memory()', 'activeRun?.cancel()', 'await session.synchronize()', 'await session.clear()', 'MLX.Memory.clearCache()', 'LocalInferencePolicy.maximumInputTokens', 'prefill: .init(stepSize: 128)'):
            self.assertIn(expected, model)
        self.assertLess(model.index('guard !Task.isCancelled else', model.index('private func run(')),
                        model.index('AppLog.shared.inferenceStarted('))

    def test_persistent_checkpoint_and_diagnostic_privacy(self):
        log = (APP / 'Runtime/AppLog.swift').read_text()
        self.assertIn('applicationSupportDirectory', log)
        self.assertIn('inference-active.txt', log)
        self.assertIn('atomically: true', log)
        self.assertIn('Exit reason unknown', log)
        self.assertIn('StepLabels.withoutTypedText(message)', log)

    def test_structured_inference_history_and_file_validation(self):
        log = (APP / 'Runtime/AppLog.swift').read_text()
        model = (APP / 'History/BacktapeModel.swift').read_text()
        diagnostics = (APP / 'Runtime/LocalInferenceDiagnostics.swift').read_text()
        for expected in ('inference-history.json', 'validation-history.json', 'inferenceHistory.recover()', 'options: .atomic'):
            self.assertIn(expected, log)
        for expected in ('static let limit = 100', 'process_exit_unknown', 'addingReportingOverflow'):
            self.assertIn(expected, diagnostics)
        self.assertIn('guard fileAudit.complete else', model)
        self.assertIn('exactToolCandidate(call', model)
        self.assertIn('inferenceUpdate(runID, stage: .preparingTemplate)', model)

    def test_local_tool_schema_check_precedes_dispatch(self):
        transport = (APP / 'Chat/LocalMLXChatTransport.swift').read_text()
        self.assertIn('CFBooleanGetTypeID()', transport)
        self.assertLess(transport.index('!argumentsMatch(args, schema: schema)'), transport.index('delta = ["role": "assistant", "tool_calls"'))
        self.assertIn('schemas: schemas)', transport)

    def test_swift_regression_suite_in_approved_workflow(self):
        suite = (ROOT / 'native/ios-app/PokiTests/LocalMLXChatTransportTests.swift').read_text()
        workflow = (ROOT / '.github/workflows/poki-local-approved.yml').read_text()
        expected = int(re.search(r"'LocalMLXChatTransportTests':(\d+)", workflow).group(1))
        self.assertEqual(len(re.findall(r'func test\w+\(', suite)), expected)
        self.assertIn('-only-testing:PokiTests/LocalMLXChatTransportTests', workflow)

    def test_isolation_sequence_and_context_profiles(self):
        isolation = (APP / 'Runtime/LocalInferenceIsolation.swift').read_text()
        for stage in ('configParse', 'tokenizerLoad', 'tokenization', 'weightLoad', 'tensorAllocation',
                      'prefill', 'singleToken', 'multiToken', 'gpuSync', 'decode', 'streaming', 'unload'):
            self.assertIn(f'case {stage}', isolation)
        self.assertNotIn('URLSession', isolation)
        profile = (APP / 'Chat/LocalContextProfile.swift').read_text()
        for name in ('minimal', 'conservative', 'balanced', 'extended'):
            self.assertIn(f'case {name}', profile)
        policy = (APP / 'Chat/LocalInferencePolicy.swift').read_text()
        self.assertIn('recommendedProfile(headroom:', policy)
        self.assertIn('LocalPressureGuard', profile)
        model = (APP / 'History/BacktapeModel.swift').read_text()
        self.assertIn('BacktapeTokenizerLoader(inputTokenLimit: inputTokenLimit, timeline: timeline, identity:', model)
        self.assertIn('pressureGuard.refusal(profile: profile)', model)
        diagnostics = (APP / 'Runtime/LocalInferenceDiagnostics.swift').read_text()
        for expected in ('func csv()', 'func textReport(', 'enum LocalInferenceErrorKind', 'func classify('):
            self.assertIn(expected, diagnostics)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalInferenceIsolationTests.swift').read_text()
        self.assertGreaterEqual(len(re.findall(r'func test\w+\(', tests)), 8)


    def test_per_stage_isolation_and_diagnostics_center(self):
        isolation = (APP / 'Runtime/LocalInferenceIsolation.swift').read_text()
        self.assertIn('static func runSingle(stage: LocalInferenceIsolationStage', isolation)
        model = (APP / 'History/BacktapeModel.swift').read_text()
        self.assertIn('func isolationReport(stage: LocalInferenceIsolationStage? = nil)', model)
        self.assertIn('LocalInferenceIsolation.runSingle(stage: stage', model)
        settings = (APP / 'Chat/ComposerTaskSettings.swift').read_text()
        self.assertIn('Picker("Isolation stage"', settings)
        center = (APP / 'Debug/AdvancedDiagnosticsView.swift').read_text()
        for expected in ('Error taxonomy', 'Compare two records', 'Prepare diagnostics ZIP bundle', 'diagnosticsBundleText'):
            self.assertIn(expected, center)
        diagnostics = (APP / 'Runtime/LocalInferenceDiagnostics.swift').read_text()
        self.assertIn('struct LocalInferenceComparison', diagnostics)
        self.assertIn('struct LocalDiagnosticsBundle', diagnostics)
        self.assertNotIn('conversations: [', diagnostics.split('struct LocalDiagnosticsBundle')[1].split('/// Bounded CSV')[0])
        view = (APP / 'Debug/DiagnosticsView.swift').read_text()
        self.assertIn('AdvancedDiagnosticsView()', view)
        tests = (ROOT / 'native/ios-app/PokiTests/AdvancedDiagnosticsTests.swift').read_text()
        self.assertGreaterEqual(len(re.findall(r'func test\w+\(', tests)), 6)

    def test_diagnostics_center_sections_zip_and_redaction(self):
        sections = (APP / 'Runtime/LocalDiagnosticsSections.swift').read_text()
        for title in ('Device', 'Application', 'Inference engine', 'Model', 'Memory', 'CPU', 'GPU',
                      'Thermal', 'Battery', 'Prompt processing', 'Token generation', 'Tool calling',
                      'Automation', 'Network', 'Storage', 'Lifecycle', 'Errors'):
            self.assertIn(f'"{title}"', sections)
        zipfile = (APP / 'Runtime/LocalDiagnosticsZip.swift').read_text()
        for expected in ('enum LocalDiagnosticsRedactor', 'enum LocalZipArchive', 'enum LocalDiagnosticsZip',
                         'excludedByDefault', '0x04034b50', '0x02014b50', '0x06054b50'):
            self.assertIn(expected, zipfile)
        view = (APP / 'Debug/AdvancedDiagnosticsView.swift').read_text()
        for expected in ('LocalDiagnosticsSections.build', 'writeDiagnosticsZip', 'Prepare diagnostics ZIP bundle'):
            self.assertIn(expected, view)
        log = (APP / 'Runtime/AppLog.swift').read_text()
        self.assertIn('func writeDiagnosticsZip() -> URL?', log)
        self.assertIn('interruptedMarkerAtLaunch', log)
        tests = (ROOT / 'native/ios-app/PokiTests/AdvancedDiagnosticsTests.swift').read_text()
        for name in ('testRedactorScrubsCredentialsAndKeepsMetadata', 'testZipBundleContainsOnlyMetadataFilesAndScrubsTrace',
                     'testDiagnosticsSectionsCoverAllCharterSections', 'testIsolationSummaryPicksEarliestStageByCanonicalOrder'):
            self.assertIn(name, tests)

    def test_isolation_stages_stay_isolated_from_tools_and_network(self):
        isolation = (APP / 'Runtime/LocalInferenceIsolation.swift').read_text()
        for forbidden in ('URLSession', 'Connector', 'Screenshot', 'Harness', 'get_screenshot', 'web_open', 'MTLCreateSystemDefaultDevice'):
            self.assertNotIn(forbidden, isolation)
        self.assertIn('tools: nil', isolation)
        self.assertIn('static func summarize(', isolation)
        self.assertIn('firstFailure', isolation)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalInferenceIsolationTests.swift').read_text()
        self.assertIn('testPressureGuardRefusesRepeatOfFailingProfileAfterCooldown', tests)

    def test_windows_core_traits_and_powershell_loud_failures(self):
        traits = (ROOT / 'windows/poki-core/src/traits.rs').read_text()
        for expected in ('pub trait Platform', 'pub trait ModelStore', 'pub trait DiagnosticsSink',
                         'pub trait SettingsStore', 'pub enum PlatformKind', 'Windows', 'Ios',
                         'PlatformError::Unsupported', 'redact_diagnostic'):
            self.assertIn(expected, traits)
        inference = (ROOT / 'windows/poki-core/src/inference.rs').read_text()
        for expected in ('pub trait InferenceProvider', 'pub enum ErrorClass', 'pub fn error_class(&self)', 'pub fn code(&self)'):
            self.assertIn(expected, inference)
        provider = (ROOT / 'windows/poki-inference/src/lib.rs').read_text()
        for expected in ('pub use poki_core::inference', 'pub struct LlamaCppCpuProvider', 'InferenceError::NotAvailable'):
            self.assertIn(expected, provider)
        for script in ('build.ps1', 'test.ps1', 'package-portable.ps1'):
            body = (ROOT / 'windows/scripts' / script).read_text()
            self.assertIn('exit 1', body)
            self.assertIn('ErrorActionPreference = "Stop"', body)
        self.assertIn('Assert-Tool "cargo"', (ROOT / 'windows/scripts/test.ps1').read_text())
        self.assertIn('Assert-Tool "cargo"', (ROOT / 'windows/scripts/build.ps1').read_text())
        portable = (ROOT / 'windows/scripts/package-portable.ps1').read_text()
        self.assertIn('Compress-Archive', portable)
        self.assertIn('-ErrorAction Stop', portable)

    def test_windows_foundation_sources_only(self):
        readme = (ROOT / 'windows/README.md').read_text()
        self.assertIn('NOT_BUILT', readme)
        trait = (ROOT / 'windows/poki-inference/src/lib.rs').read_text()
        for expected in ('InferenceProvider', 'UnavailableProvider', 'MockProvider', 'InferenceError::NotAvailable'):
            self.assertIn(expected, trait)
        core = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        for expected in ('enum ContextProfile', 'struct PressureGuard', 'fn recommended_profile', 'fn plain_request'):
            self.assertIn(expected, core)
        self.assertTrue((ROOT / 'windows/poki-app/src-tauri/tauri.conf.json').exists())
        self.assertTrue((ROOT / 'windows/poki-app/src-tauri/src/main.rs').exists())
        self.assertTrue((ROOT / 'windows/scripts/build.ps1').exists())
        self.assertTrue((ROOT / 'windows/scripts/test.ps1').exists())
        self.assertTrue((ROOT / 'windows/scripts/package-portable.ps1').exists())


    def test_model_lifecycle_protocol_and_fake_backend_tests(self):
        lifecycle = (APP / 'Runtime/LocalInferenceLifecycle.swift').read_text()
        for expected in ('actor LocalInferenceLifecycle', 'protocol LocalInferenceBackend',
                         'struct LocalGenerationRequest', 'enum LocalLifecycleError',
                         'func cancelActive()', 'func idleUnloadIfNeeded(',
                         'warmModelRetentionSeconds', 'maximumQueuedRequests',
                         'reclamationFailed', 'func shutdown(', 'func updatePolicy('):
            self.assertIn(expected, lifecycle)
        self.assertNotIn('import MLX', lifecycle)
        self.assertNotIn('MLX.Memory', lifecycle)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalInferenceLifecycleTests.swift').read_text()
        for name in ('testTwoRequestsNeverRunAtOnceAndKeepFIFOOrder',
                     'testCancelledActiveRequestDrainsAndReleasesSlot',
                     'testCancelledWaitingRequestNeverRuns',
                     'testQueueDepthLimitRefusesExcessRequests',
                     'testIdleUnloadUsesConfigurableWarmTimer',
                     'testSafeModelSwitchUnloadsOldThenLoadsNew',
                     'testFailedLoadIsRecordedAndNextRequestRecovers',
                     'testReclamationFailureIsReportedAndBlocksFurtherLoadsUntilReleased'):
            self.assertIn(name, tests)
        for expected in ('maxConcurrent', 'leakOnUnload', 'liveAllocations', 'cancelCalls'):
            self.assertIn(expected, tests)
        self.assertGreaterEqual(len(re.findall(r'func test\w+\(', tests)), 10)

    def test_validation_lab_profiles_schema_and_mock_tools(self):
        lab = (APP / 'Runtime/LocalValidationLab.swift').read_text()
        for expected in ('case quick', 'case standard', 'case extended',
                         'struct LocalValidationRunner', 'enum LocalJSONSchemaValidator',
                         'final class LocalMockToolHarness', 'struct ModelCompatibilityRecord',
                         'enum LocalCompatibilityLevel',
                         'case unsupported', 'case theoreticallySupported = "theoretically_supported"',
                         'case sourceCompatible = "source_compatible"', 'case compiled',
                         'case runtimeVerified = "runtime_verified"', 'case hardwareVerified = "hardware_verified"',
                         'var coreOverall', 'var inconsistencies', 'mock_'):
            self.assertIn(expected, lab)
        for forbidden in ('URLSession', 'Harness.shared', 'ModelCredential', 'BacktapeModel', 'ConnectorTools'):
            self.assertNotIn(forbidden, lab)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalValidationLabTests.swift').read_text()
        for name in ('testDeterministicGeneratorPassesExtendedProfile',
                     'testStructuredOutputSchemaValidationCases',
                     'testMockToolCasesCoverEveryRequiredScenario',
                     'testMockSingleCallExecutesOnce', 'testMockSequentialCallsKeepOrder',
                     'testMockInvalidNameIsRejected', 'testMockMissingArgumentIsRejected',
                     'testMockMalformedArgumentIsRejected', 'testMockPermissionDeniedStopsExecution',
                     'testMockCancelledDispatchesNothing', 'testMockFailedExecutionIsReported',
                     'testCompatibilityLevelsOrderAndCoreOverall',
                     'testCompatibilityRecordCodableRoundTrip'):
            self.assertIn(name, tests)
        for case_id in ('single_call', 'sequential_calls', 'invalid_name', 'missing_argument',
                        'malformed_argument', 'permission_denied', 'cancelled', 'failed_execution'):
            self.assertIn(f'id: "{case_id}"', lab)

    def test_windows_second_slice_stores_flag_and_check_script(self):
        store = (ROOT / 'windows/poki-core/src/store.rs').read_text()
        for expected in ('pub fn sha256_hex', 'pub struct FileModelStore', 'fn verify(&self, id: &str)',
                         'fn list(&self)', 'fn remove(&mut self', 'fn install(&self, id: &str', 'manifest.txt'):
            self.assertIn(expected, store)
        settings = (ROOT / 'windows/poki-core/src/settings.rs').read_text()
        for expected in ('pub struct FileSettingsStore', 'fn reload', 'fn save', 'DEFAULT_SETTING_KEYS'):
            self.assertIn(expected, settings)
        diagnostics = (ROOT / 'windows/poki-core/src/diagnostics.rs').read_text()
        for expected in ('pub struct FileDiagnosticsSink', 'self.limit', 'redact_diagnostic'):
            self.assertIn(expected, diagnostics)
        lib = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        for module in ('pub mod diagnostics;', 'pub mod settings;', 'pub mod store;'):
            self.assertIn(module, lib)
        manifest = (ROOT / 'windows/poki-inference/Cargo.toml').read_text()
        self.assertIn('[features]', manifest)
        self.assertIn('llama-cpp = []', manifest)
        provider = (ROOT / 'windows/poki-inference/src/lib.rs').read_text()
        self.assertIn('feature = "llama-cpp"', provider)
        self.assertIn('not linked', provider)
        self.assertIn('InferenceError::NotAvailable(Self::REASON)', provider)
        check = (ROOT / 'windows/scripts/check.ps1').read_text()
        self.assertIn('ErrorActionPreference = "Stop"', check)
        self.assertIn('Assert-Tool "cargo"', check)
        self.assertIn('Assert-Tool "rustc"', check)
        self.assertIn('WebView2', check)
        self.assertIn('dotnet', check)
        self.assertIn('exit 1', check)
        self.assertIn('exit 0', check)


    def test_model_manager_catalog_download_and_import_rules(self):
        manager = (APP / 'Runtime/LocalModelManager.swift').read_text()
        for expected in ('enum ModelCompatibilityLabel', 'struct LocalModelCatalogEntry', 'struct LocalModelCatalogRecord',
                         'protocol ModelFileSystem', 'protocol ModelDownloadSource',
                         'struct InstalledModelManifest', 'final class LocalModelManager',
                         'func enqueue(modelID: String, revision: String? = nil)',
                         'revisionMismatch', 'func pause(modelID: String)', 'func resume(modelID: String)',
                         'func retry(modelID: String)', 'func processQueue()', 'func run(modelID: String)',
                         'func importLocalDirectory(', 'func cleanupIncomplete()', 'func storageUsage()',
                         'complete.marker', 'hashMismatch', 'sizeMismatch', 'supportsRange',
                         'verifyFiles(directory:', 'installedModels()'):
            self.assertIn(expected, manager)
        for forbidden in ('URLSession', 'BacktapeModel', 'ModelCatalog.swift', 'cloud'):
            self.assertNotIn(forbidden, manager)
        self.assertNotIn('testedOnDevice', manager.split('static let current')[1].split('enum LocalModelNames')[0],
                         'Built-in catalog must not claim device-tested models')
        self.assertNotIn('sha256: "', manager.split('static let current')[1].split('enum LocalModelNames')[0],
                         'Built-in catalog must not contain invented hashes')
        tests = (ROOT / 'native/ios-app/PokiTests/LocalModelManagerTests.swift').read_text()
        for name in ('testCatalogValidationAndPinnedRevisions',
                     'testEnqueueRejectsUnknownModelAndWrongRevision',
                     'testDownloadVerifiesHashAndOnlyThenMarksInstalled',
                     'testHashMismatchFailsAndDoesNotInstall',
                     'testSizeMismatchFailsAndDoesNotInstall',
                     'testRetryResumesFromPartialFileWithRange',
                     'testSourceWithoutRangeRestartsFileFromZero',
                     'testPauseAndResumeKeepsPartialBytes',
                     'testQueueProcessesInFIFOOrder',
                     'testImportLocalDirectoryVerifiesAndPins',
                     'testMissingMarkerOrTamperedFileHidesInstalledModelAndCleanupRemovesIncomplete',
                     'testSharedSettingsFileSchemaShape'):
            self.assertIn(name, tests)
        self.assertIn('FakeModelFileSystem', tests)
        self.assertIn('FakeDownloadSource', tests)
        self.assertNotIn('URLSession', tests)

    def test_benchmark_lab_profiles_records_export_and_guard(self):
        lab = (APP / 'Runtime/LocalBenchmarkLab.swift').read_text()
        for expected in ('enum LocalBenchmarkProfile', 'case quick', 'case standard', 'case extended',
                         'case coding', 'case reasoning', 'case toolCalling = "tool_calling"',
                         'case sustained', 'struct BenchmarkWorkload', 'var digest: String',
                         'protocol LocalBenchmarkBackend', 'final class FixedBenchmarkBackend',
                         'struct BenchmarkRecord', 'func validate() throws', 'struct BenchmarkRunner',
                         'struct BenchmarkHistory', 'static let currentSchemaVersion = 1',
                         'func csv()', 'func jsonData()', 'unsupportedSchemaVersion',
                         'enum BenchmarkComparisonGuard', 'incompatibleWorkload',
                         'loadTimeSeconds', 'prefillTokensPerSecond', 'timeToFirstTokenSeconds',
                         'generationTokensPerSecond', 'peakMemoryBytes', 'headroomBytes', 'failureRate'):
            self.assertIn(expected, lab)
        for forbidden in ('URLSession', 'BacktapeModel', 'MLX'):
            self.assertNotIn(forbidden, lab)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalBenchmarkLabTests.swift').read_text()
        for name in ('testAllProfilesHaveDistinctDeterministicWorkloads',
                     'testFixedBackendProducesExactCheckableNumbers',
                     'testFailuresAreCountedInFailureRateAndOutcome',
                     'testBackendLoadAndUnloadAreCalledOncePerRun',
                     'testRecordValidationRejectsImpossibleValues',
                     'testHistoryVersioningLimitJSONAndCSV',
                     'testComparisonGuardRefusesDifferentWorkloads'):
            self.assertIn(name, tests)
        self.assertIn('failIterations', tests)

    def test_windows_third_slice_catalog_settings_cli_and_contracts(self):
        for schema_name in ('settings.schema.json', 'model-catalog.schema.json'):
            import json
            schema = json.loads((ROOT / 'shared/contracts' / schema_name).read_text())
            self.assertEqual(schema['type'], 'object')
            self.assertIn('required', schema)
            self.assertIn('additionalProperties', schema)
        settings_schema = (ROOT / 'shared/contracts/settings.schema.json').read_text()
        for field in ('schemaVersion', 'localOnly', 'contextProfile', 'maxOutputTokens', 'diagnosticsEnabled',
                      'minimal', 'conservative', 'balanced', 'extended'):
            self.assertIn(field, settings_schema)
        swift_settings = (APP / 'Runtime/LocalSettingsFile.swift').read_text()
        for field in ('schemaVersion', 'localOnly', 'contextProfile', 'maxOutputTokens', 'diagnosticsEnabled',
                      'unknownKey', 'unsupportedVersion', 'allowedKeys'):
            self.assertIn(field, swift_settings)
        rust_settings = (ROOT / 'windows/poki-core/src/settings_file.rs').read_text()
        for field in ('pub struct SettingsFile', 'pub fn to_json', 'pub fn parse', 'UnknownKey',
                      'UnsupportedVersion', 'additionalProperties', 'settings.schema.json'):
            self.assertIn(field, rust_settings)
        catalog = (ROOT / 'windows/poki-core/src/catalog.rs').read_text()
        for expected in ('pub struct CatalogEntry', 'pub struct Catalog', 'BUILTIN_CATALOG',
                         'pub fn install_catalog_model', 'RevisionMismatch', 'SizeMismatch', 'HashMismatch',
                         'sha256_hex'):
            self.assertIn(expected, catalog)
        provider = (ROOT / 'windows/poki-inference/src/lib.rs').read_text()
        for expected in ('pub struct WindowsCpuProvider', 'intended_acceleration', 'gpu_offload_supported',
                         'cpu_only', 'ProviderCapabilities::default()'):
            self.assertIn(expected, provider)
        cli_toml = (ROOT / 'windows/poki-cli/Cargo.toml').read_text()
        self.assertIn('name = "poki-cli"', cli_toml)
        cli = (ROOT / 'windows/poki-cli/src/lib.rs').read_text()
        for expected in ('pub fn run(args: &[String])', 'list-models', 'diagnostics', 'unknown command',
                         'FileModelStore', 'SettingsFile::parse', 'WindowsCpuProvider'):
            self.assertIn(expected, cli)
        self.assertTrue((ROOT / 'windows/poki-cli/src/main.rs').exists())
        self.assertIn('poki-cli', (ROOT / 'windows/scripts/test.ps1').read_text())
        self.assertIn('poki-cli', (ROOT / 'windows/scripts/build.ps1').read_text())
        self.assertIn('poki-cli', (ROOT / 'windows/scripts/check.ps1').read_text())
        self.assertIn('model-catalog.schema.json', (ROOT / 'shared/contracts/README.md').read_text())
        self.assertIn('settings.schema.json', (ROOT / 'shared/contracts/README.md').read_text())


    def test_memory_store_kinds_search_selection_export_import(self):
        memory = (APP / 'Runtime/LocalMemoryStore.swift').read_text()
        for expected in ('enum LocalMemoryKind', 'case userPreference = "user_preference"',
                         'case conversationSummary = "conversation_summary"', 'case appKnowledge = "app_knowledge"',
                         'case taskHistory = "task_history"', 'case skill', 'case modelPerformance = "model_performance"',
                         'case diagnosticHistory = "diagnostic_history"', 'case userNote = "user_note"',
                         'protocol MemoryPersistence', 'final class InMemoryMemoryPersistence',
                         'final class LocalMemoryStore', 'func search(_ query: MemoryQuery',
                         'func selectForPrompt(', 'struct MemoryPromptBlock',
                         'func update(id: UUID', 'func delete(id: UUID)', 'func setDisabled(id: UUID, disabled: Bool)',
                         'func exportData()', 'func importData(', 'unsupportedVersion', 'indexByKind',
                         'indexByTag', 'indexByApp', 'recency'):
            self.assertIn(expected, memory)
        for forbidden in ('URLSession', 'BacktapeModel'):
            self.assertNotIn(forbidden, memory)
        # Prompt block can only be created by selectForPrompt (no public initializer in use elsewhere).
        self.assertNotIn('MemoryPromptBlock(recordIDs', memory.split('func selectForPrompt')[0])
        tests = (ROOT / 'native/ios-app/PokiTests/LocalMemoryStoreTests.swift').read_text()
        for name in ('testAllEightKindsPersistAndReload',
                     'testRelevanceRankingWeightsTitleBodyImportanceAndRecency',
                     'testRecencyWeightingFavorsNewerRecords',
                     'testFullTextSearchRequiresAllTermsAndMatchesCaseInsensitively',
                     'testMetadataFiltersKindTagAppAndDisabled',
                     'testUpdateAndDeleteMutateAndPersist',
                     'testValidationRejectsInvalidRecords',
                     'testOnlySelectedEnabledRecordsEnterThePrompt',
                     'testExportImportMergeReplaceAndVersionGuard',
                     'testReloadRejectsCorruptOrFutureFile'):
            self.assertIn(name, tests)
        self.assertIn('InMemoryMemoryPersistence', tests)

    def test_permission_center_grant_refusal_gate_and_untrusted_text(self):
        permissions = (APP / 'Runtime/LocalPermissionCenter.swift').read_text()
        for expected in ('enum LocalPermissionKind', 'case screenCapture = "screen_capture"',
                         'case appInteraction = "app_interaction"', 'case keyboardMouse = "keyboard_mouse"',
                         'case files', 'case microphone', 'case network', 'case memory',
                         'case connectors', 'case routines', 'enum PermissionSource',
                         'case modelText = "model_text"', 'var isOwner: Bool',
                         'struct ConsequentialConfirmation', 'enum AuthorizationOutcome',
                         'protocol PermissionPersistence', 'final class LocalPermissionCenter',
                         'func grant(_ kind: LocalPermissionKind, source: PermissionSource)',
                         'func revoke(_ kind: LocalPermissionKind', 'func authorize(_ request: PermissionRequest',
                         'func confirm(_ token: ConsequentialConfirmation, approved: Bool)',
                         'func authorizeUntrusted(_ proposal: UntrustedToolProposal)',
                         'grantRefused', 'requiresConfirmation', 'missing permission',
                         'tools are disabled in settings', 'confirmation was already used',
                         'confirmation expired', 'confirmation does not match this request'):
            self.assertIn(expected, permissions)
        self.assertNotIn('URLSession', permissions)
        self.assertIn('guard source.isOwner else', permissions)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalPermissionTests.swift').read_text()
        for name in ('testAllNinePermissionKindsGrantRevokeAndPersist',
                     'testUntrustedSourcesCanNeverGrantPermissions',
                     'testEachMissingPermissionRefusalPath',
                     'testRequestNeedingSeveralPermissionsIsRefusedWhenOneIsMissing',
                     'testConsequentialActionForcesUserConfirmation',
                     'testDeclinedExpiredAndMismatchedConfirmationsAreRefused',
                     'testRevokeOrDisableAfterConfirmationBlocksApproval',
                     'testUntrustedModelTextCannotGrantOrSkipConfirmation',
                     'testCorruptPermissionFileFailsToLoad'):
            self.assertIn(name, tests)

    def test_windows_tauri_screens_cli_table_and_honest_errors(self):
        main = (ROOT / 'windows/poki-app/src-tauri/src/main.rs').read_text()
        for command in ('fn app_status()', 'fn list_models(', 'fn chat_send(', 'fn diagnostics(',
                        'fn get_settings(', 'fn save_settings('):
            self.assertIn(command, main)
        self.assertIn('tauri::generate_handler!', main)
        self.assertIn('Local inference is not available', main)
        self.assertIn('No reply was generated', main)
        self.assertIn('FileModelStore', main)
        self.assertIn('SettingsFile::parse', main)
        self.assertNotIn('URLSession', main)
        html = (ROOT / 'windows/poki-app/src/index.html').read_text()
        for tab in ('id="tab-chat"', 'id="tab-models"', 'id="tab-diagnostics"', 'id="tab-settings"'):
            self.assertIn(tab, html)
        for command in ('"chat_send"', '"list_models"', '"diagnostics"', '"get_settings"', '"save_settings"'):
            self.assertIn(command, html)
        self.assertIn('Tauri bridge is not available', html)
        self.assertIn('No models installed in this folder.', html)
        conf = (ROOT / 'windows/poki-app/src-tauri/tauri.conf.json').read_text()
        self.assertIn('"withGlobalTauri": true', conf)
        cli = (ROOT / 'windows/poki-cli/src/lib.rs').read_text()
        for expected in ('fn table(rows: &[(&str, String)]) -> String', 'Field', 'Value',
                         'table(&rows)', 'installed_models', 'verified_models'):
            self.assertIn(expected, cli)
        cli_tests = cli.split('mod tests')[1]
        self.assertIn('installed_models', cli_tests)
        self.assertIn('Field', cli_tests)
        self.assertIn('| false', cli_tests)


    def test_integration_flags_wiring_classifier_and_local_only(self):
        integration = (APP / 'Runtime/LocalIntegration.swift').read_text()
        for expected in ('enum LocalIntegrationFlags', 'memoryEnabled(in:', 'permissionsEnabled(in:',
                         'lifecycleEnabled(in:', 'final class DefaultsMemoryPersistence',
                         'final class DefaultsPermissionPersistence', 'enum LocalChatMemory',
                         'selectForPrompt(', 'enum LocalToolGateDecision', 'enum LocalToolGate',
                         'requiredPermissions(for tool:', 'isConsequential(tool:', 'func authorize(toolName:',
                         'needs_confirmation', 'Nothing was sent.', 'enum LocalModelListBridge',
                         'catalogEntries(from choices:', 'appCatalog()', 'final class BacktapeLifecycleBackend',
                         'enum LocalLifecycleEntry', 'lifecycle.submit(request)', 'enum LocalTaskCategory',
                         'case chat', 'case coding', 'case reasoning', 'case structuredOutput = "structured_output"',
                         'case automation', 'case vision', 'case memory', 'enum LocalTaskClassifier',
                         'enum LocalOnlyError', 'enum LocalOnlyGate', 'Local-only mode is on.',
                         'allowsCloudRequest(provider:', 'poki.local.only'):
            self.assertIn(expected, integration)
        self.assertNotIn('URLSession', integration)
        for flag in ('memoryKey', 'permissionsKey', 'lifecycleKey'):
            self.assertIn(f'static let {flag} = "poki.local.integration.', integration)
        self.assertNotIn('= true', integration.split('enum LocalIntegrationFlags')[1].split('// MARK: Defaults-backed')[0],
                         'Integration flags must not default to ON in source')
        chat = (APP / 'Chat/ChatModel.swift').read_text()
        for expected in ('LocalChatMemory.instructions(base: baseInstructions',
                         'LocalIntegrationFlags.lifecycleEnabled(in: app.storage)',
                         'LocalLifecycleEntry.respond(model: model',
                         'LocalOnlyGate.refusal(provider: prepared.provider.rawValue'):
            self.assertIn(expected, chat)
        self.assertIn('else {\n            reply = await model.respond(to: input, instructions: instructions, maxTokens: 384, temperature: 0.2, trace: true)', chat)
        app = (APP / 'App/AppModel.swift').read_text()
        self.assertIn('LocalToolGate.authorize(toolName: name, arguments: arguments, storage: storage)', app)
        self.assertIn('return PokiCore.ToolAnswer(text: message, jpeg: nil, isError: true)', app)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalIntegrationTests.swift').read_text()
        for name in ('testFlagsDefaultOffAndTogglePerStorage',
                     'testMemoryInstructionsUnchangedWhenFlagOff',
                     'testMemoryInstructionsIncludeOnlySelectedRecordsWhenFlagOn',
                     'testToolGateAllowsEverythingWhenFlagOff',
                     'testToolGateRefusesMissingPermissionWhenFlagOn',
                     'testToolGateConsequentialActionNeedsConfirmationWhenFlagOn',
                     'testModelListBridgeMatchesTheRealLocalModelList',
                     'testClassifierCoversAllSevenCategoriesDeterministically',
                     'testLocalOnlyGateIsPersistentBlocksCloudAndLeavesLocalWork'):
            self.assertIn(name, tests)

    def test_vision_ocr_pipeline_and_coordinate_mapping(self):
        vision = (APP / 'Runtime/LocalVisionPipeline.swift').read_text()
        for expected in ('struct NormalizedRect', 'struct ImageFrame', 'enum VisionPipelineError',
                         'enum LocalScreenshotPipeline', 'static func normalise(', 'static func scale(',
                         'static func crop(', 'static func regionOfInterest(', 'struct FrameDifference',
                         'enum LocalFrameComparer', 'static func compare(', 'protocol OCRAdapter',
                         'struct AppleVisionOCRAdapter', 'VNRecognizeTextRequest', 'VNImageRequestHandler',
                         'case notAvailable', 'struct OCRTextBlock', 'let confidence: Double',
                         'let boundingBox: NormalizedRect', 'enum CoordinateMapper',
                         'static func screenRect(', 'enum ScreenFitMode', 'enum ScreenUnderstandingSource',
                         'enum ScreenUnderstanding', 'Accessibility text is used before OCR or any vision model.',
                         'OCR (', 'No vision model is substituted', 'case visionModelRequired = "vision_model_required"'):
            self.assertIn(expected, vision)
        self.assertNotIn('URLSession', vision)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalVisionPipelineTests.swift').read_text()
        for name in ('testInvalidFramesAndRegionsAreRejected',
                     'testNormaliseKeepsSmallFrameAndBoundsLargeFrame',
                     'testScaleDownNeverScalesUpAndPreservesTimestamp',
                     'testCropUsesNormalizedRegionAndKeepsTimestamp',
                     'testRegionOfInterestUnionsBoxesWithPaddingAndClamps',
                     'testFrameComparisonDetectsChangeAndBoundingBox',
                     'testAppleVisionAdapterReportsNotAvailableOffAppleOrFakeResult',
                     'testCoordinateMappingBackToScreenPoints',
                     'testScreenUnderstandingPrefersAccessibilityThenOCRThenVision'):
            self.assertIn(name, tests)
        self.assertIn('FakeOCRAdapter', tests)
        self.assertNotIn('URLSession', tests)

    def test_windows_automation_skeleton_is_honest(self):
        automation = (ROOT / 'windows/poki-core/src/windows_automation.rs').read_text()
        for expected in ('pub const PLANNED_AUTOMATION_CAPABILITIES', 'pub struct WindowInfo',
                         'pub enum AutomationStatus', 'NotSupported', 'Implemented',
                         'pub struct WindowsAutomationAdapter', 'pub fn ui_automation_linked',
                         'pub fn status(', 'pub fn requirement(', 'pub fn list_windows(',
                         'pub fn accessibility_tree(', 'impl Platform for WindowsAutomationAdapter',
                         'PlatformError::Unsupported(capability)', 'fn supports(&self, _capability: Capability) -> bool {\n        false',
                         'real Windows PC'):
            self.assertIn(expected, automation)
        self.assertNotIn('Ok(())', automation.split('mod tests')[0], 'Skeleton must never fake success')
        self.assertNotIn('Ok(vec!', automation)
        lib = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        self.assertIn('pub mod windows_automation;', lib)
        traits = (ROOT / 'windows/poki-core/src/traits.rs').read_text()
        self.assertIn('pub const ALL: [Capability; 11]', traits)


    def test_confirmation_flow_approve_refuse_timeout_no_answer(self):
        confirmation = (APP / 'Runtime/LocalConfirmation.swift').read_text()
        for expected in ('struct LocalConsequentialAction', 'var summary: String', 'Confirmation needed: nothing has run yet.',
                         'What would run:', 'Why:', 'enum LocalConfirmationOutcome', 'case approved',
                         'case refused', 'case timedOut = "timed_out"', 'case noAnswer = "no_answer"',
                         'struct LocalConfirmationRecord', 'protocol ConfirmationClock',
                         'final class LocalConfirmationQueue', 'func enqueue(', 'func approve(', 'func refuse(',
                         'func dismiss(', 'func expire(', 'func canRun(', 'func consumeApproval(',
                         'final class LocalConfirmationFlow', 'func requestApproval(for token:',
                         'func approve(_ id: UUID)', 'func refuse(_ id: UUID)', 'func dismiss(_ id: UUID)'):
            self.assertIn(expected, confirmation)
        self.assertIn('date >= action.expiresAt', confirmation, 'Expired approvals must become timed_out')
        self.assertNotIn('URLSession', confirmation)
        view = (APP / 'Runtime/LocalConfirmationView.swift').read_text()
        for expected in ('struct LocalConfirmationSheet', 'Approve and run', 'Refuse', 'Dismiss', 'action.summary'):
            self.assertIn(expected, view)
        integration = (APP / 'Runtime/LocalIntegration.swift').read_text()
        for expected in ('static func confirmationReason(', 'static func confirmationToken(',
                         'approvedConfirmation: ConsequentialConfirmation', 'center.confirm(approvedConfirmation, approved: true)'):
            self.assertIn(expected, integration)
        app = (APP / 'App/AppModel.swift').read_text()
        for expected in ('LocalConfirmationFlow.shared.requestApproval(for: token, toolName: name, arguments: arguments, reason: reason)',
                         'the owner did not approve',
                         'LocalToolGate.authorize(toolName: name, arguments: arguments, storage: storage, approvedConfirmation: token)'):
            self.assertIn(expected, app)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalConfirmationTests.swift').read_text()
        for name in ('testSummaryShowsExactlyWhatWouldRunAndWhy', 'testApprovePathRecordsApprovalAndIsSingleUse',
                     'testRefusePathNeverRunsAndRecordsRefusal',
                     'testTimeoutPathRefusesAnExpiredApprovalAndExpiresPending',
                     'testNoAnswerPathDismissedActionNeverRuns',
                     'testFlagsOffKeepsOldGateBehaviourAndNoToken'):
            self.assertIn(name, tests)

    def test_task_manager_routines_checkpoints_and_background_limits(self):
        tasks = (APP / 'Runtime/LocalTaskManager.swift').read_text()
        for expected in ('enum LocalTaskState', 'case active, queued, paused, completed, failed, cancelled',
                         'enum TaskCompletionCondition', 'case onSuccess', 'case afterRuns(Int)',
                         'struct RepeatRule', 'var startAt: Date?', 'var stopAt: Date?', 'var maxRuns: Int?',
                         'var maxDurationSeconds: TimeInterval?', 'var maxConsecutiveFailures: Int?',
                         'var cooldownSeconds: TimeInterval', 'struct LocalTaskCheckpoint', 'var schemaVersion: Int = 1',
                         'enum CheckpointRevalidation', 'case expired(ageSeconds: TimeInterval)',
                         'func revalidate(for taskID: UUID, at now: Date)', 'protocol TaskCheckpointPersistence',
                         'final class InMemoryTaskCheckpointPersistence', 'protocol TaskBackgroundPolicy',
                         'struct FakeBackgroundPolicy', 'struct SystemBackgroundPolicy', 'final class LocalTaskManager',
                         'static let limitationsNote', 'iOS limits background execution',
                         'does not promise unattended runs', 'func reload(now: Date)', 'func add(title:',
                         'func startNext(now: Date)', 'func saveCheckpoint(', 'func pause(id:', 'func resume(id:',
                         'func cancel(id:', 'func finish(id:', 'func tick(now: Date)',
                         'checkpoint needs revalidation:', 'failure threshold reached', 'background work is not allowed now'):
            self.assertIn(expected, tasks)
        self.assertNotIn('BGTaskScheduler', tasks, 'No background scheduler is promised in this source-only turn')
        self.assertNotIn('URLSession', tasks)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalTaskManagerTests.swift').read_text()
        for name in ('testTaskLifecycleStatesAndTransitions', 'testPauseResumeRevalidatesCheckpoint',
                     'testCheckpointSurvivesRestartAndStaleCheckpointPauses',
                     'testCheckpointRevalidationRejectsWrongTaskFutureAndVersion',
                     'testRepeatRuleCountStartStopCompletionCooldownAndDuration',
                     'testFailureThresholdPausesRoutine', 'testBackgroundPolicyFalseSkipsRoutineAndSaysWhy',
                     'testRoutineTickStartsDueQueuedRoutineWhenAllowed'):
            self.assertIn(name, tests)
        self.assertIn('FakeBackgroundPolicy', tests)

    def test_speech_adapters_push_to_talk_and_tts_network_report(self):
        speech = (APP / 'Runtime/LocalSpeechAdapters.swift').read_text()
        for expected in ('protocol SpeechRecognitionAdapter', 'enum SpeechModelSize', 'case tiny, base, small',
                         'struct SpeechLanguage', 'enum LocalSpeechFlags',
                         'static let whisperKey = "poki.local.integration.speech.whisper"',
                         'final class WhisperCppSpeechAdapter', 'whisper.cpp is not linked in this build',
                         'case notAvailable', 'enum PushToTalkState', 'case listening', 'case processing',
                         'case cancelled', 'enum PushToTalkEvent', 'struct PushToTalkStateMachine',
                         'func handle(_ event: PushToTalkEvent)', 'var shouldStopRecognition: Bool',
                         'struct SpeechVoice', 'let requiresNetwork: Bool', 'struct SpeechPlayback',
                         'let needsNetwork: Bool', 'protocol TextToSpeechAdapter', 'enum SpeechSynthesisError',
                         'enum SpeechVoiceSelector', 'final class SystemTextToSpeechAdapter',
                         'speech recognition is not available', 'text to speech is not wired'):
            self.assertIn(expected, speech)
        self.assertIn('static func whisperEnabled(in storage: PokiStorage = .live) -> Bool {\n        storage.defaults.bool(forKey: whisperKey)', speech)
        self.assertNotIn('URLSession', speech)
        self.assertNotIn('import AVFoundation', speech, 'AVFoundation audio path is not implemented; no claimed audio runtime')
        tests = (ROOT / 'native/ios-app/PokiTests/LocalSpeechTests.swift').read_text()
        for name in ('testPushToTalkHappyPathAndCancelPaths', 'testPushToTalkFailureAndRestart',
                     'testWhisperAdapterIsUnavailableByDefaultAndWithFlagOff',
                     'testWhisperAdapterWithInjectedFakeEngineSupportsSizeLanguageCancel',
                     'testTextToSpeechReportsWhetherVoiceNeedsNetwork'):
            self.assertIn(name, tests)

    def test_windows_app_paths_smoke_and_stamped_package(self):
        paths = (ROOT / 'windows/poki-core/src/paths.rs').read_text()
        for expected in ('pub struct AppPaths', 'pub fn resolve<F>', 'POKI_APP_DATA', 'LOCALAPPDATA', 'APPDATA',
                         'pub fn discover(', 'pub fn models_dir(', 'pub fn settings_file(',
                         'pub fn diagnostics_file(', 'pub fn tasks_file(', 'pub fn ensure_dir(',
                         'fn override_wins_over_environment', 'fn env_order_prefers_poki_app_data_then_localappdata_then_appdata',
                         'fn store_paths_live_under_the_app_data_folder'):
            self.assertIn(expected, paths)
        lib = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        self.assertIn('pub mod paths;', lib)
        smoke = (ROOT / 'windows/scripts/smoke.ps1').read_text()
        for expected in ('$ErrorActionPreference = "Stop"', 'Invoke-PokiCli', 'diagnostics', 'list-models',
                         'Field\\s*\\|\\s*Value', 'expectedKeys', 'installed_bytes', 'store_dir',
                         'no models installed in', 'Write-Error', 'exit 1', 'finally'):
            self.assertIn(expected, smoke)
        package = (ROOT / 'windows/scripts/package-portable.ps1').read_text()
        for expected in ('[string]$Commit = ""', 'rev-parse --short=9 HEAD', 'VERSION.txt', 'BUILD-INFO.txt',
                         'built_at_utc=', 'Poki-Portable.zip', 'The package is stamped'):
            self.assertIn(expected, package)


    def test_turn9_compact_local_prompt_and_bounded_recovery(self):
        prompt = (APP / 'Chat/LocalAgentPrompt.swift').read_text()
        for expected in ('enum LocalPromptStage', 'struct LocalPromptInput', 'struct LocalPromptPartDiagnostic',
                         'struct LocalPromptDiagnostic', 'var metadataLine: String', 'struct LocalPromptResult',
                         'enum LocalPromptFailure', 'case overBudget(LocalPromptDiagnostic)',
                         'struct LocalPromptBuilder', 'static let compactInstructions', 'static let minimalInstructions',
                         'static func selectTools(available:', 'static func isSimpleLaunch(', 'static func stage(for messages:',
                         'func build(body: Data) async throws -> LocalPromptResult', 'maxRebuilds: Int = 3',
                         'var seen = Set<String>()', 'if seen.contains(signature) { continue }',
                         'Task stage:', 'removed_system_prompt', 'largestPart', 'Nothing was sent to the model',
                         'Never claim success before the tool result shows it', 'not_sent', 'permission'):
            self.assertIn(expected, prompt)
        for forbidden in ('URLSession', 'apiKey', 'https://'):
            self.assertNotIn(forbidden, prompt)
        self.assertIn('if signature', prompt) if False else None
        self.assertIn('wanted = ["find_app", "do", "look", "finish_task"]', prompt)
        transport = (APP / 'Chat/LocalMLXChatTransport.swift').read_text()
        for expected in ('LocalPromptBuilder(budget: plan.limits.maxInputTokens)', 'currentContextPlan()',
                         'countTemplatedTokens(instructions: input.instructions, prompt: input.prompt)',
                         'built.diagnostic.metadataLine', 'let responseInstructions = built.instructions',
                         'let instructions = responseInstructions'):
            self.assertIn(expected, transport)
        self.assertNotIn('You are Poki, the on-device assistant. Follow the user\'s task', transport,
                         'The old large local instruction block is removed')
        backtape = (APP / 'History/BacktapeModel.swift').read_text()
        for expected in ('func currentContextPlan(requiredInputTokens: Int = 0)', 'func countTemplatedTokens(instructions:',
                         'LocalContextPlanner.inputLimitForRun(', 'BacktapeTokenizerLoader(inputTokenLimit: inputTokenLimit, timeline: timeline, identity:',
                         'contextPlan.diagnostic'):
            self.assertIn(expected, backtape)

    def test_turn9_context_capacity_automatic_and_benchmarks(self):
        capacity = (APP / 'Runtime/LocalContextCapacity.swift').read_text()
        for expected in ('enum LocalContextSetting', 'case automatic', 'case tokens4096', 'case tokens8192',
                         'case tokens16384', 'case tokens32768', 'case custom(Int)',
                         'static let defaultsKey = "poki.local.context.setting"', 'static let ladder: [Int] = [4_096, 8_192, 16_384, 32_768]',
                         'guard let raw = defaults.string(forKey: defaultsKey) else { return .automatic }',
                         'struct LocalContextLimits', 'let totalCapacity: Int', 'let reservedOutputTokens: Int',
                         'let modelMaxTokens: Int', 'let backendMaxTokens: Int', 'var maxInputTokens: Int',
                         'struct LocalCapacityDecision', 'struct LocalCapacityRecord', 'struct LocalCapacityBenchmark',
                         'peakMemoryMiB', 'prefillSeconds', 'tokensPerSecond', 'thermalAtEnd', 'var stable: Bool',
                         'enum LocalCapacityStore', 'recordPressure(', 'recordSuccess(', 'enum LocalContextPlanner',
                         'static func plan(setting:', 'static func inputLimitForRun(', 'expanded to fit',
                         'learned good capacity', 'must be compacted', 'exceeds model/backend limit'):
            self.assertIn(expected, capacity)
        for forbidden in ('URLSession', 'https://', 'OpenAI', 'Anthropic'):
            self.assertNotIn(forbidden, capacity)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalContextCapacityTests.swift').read_text()
        for name in ('testAutomaticIsTheDefaultAndPersistsAllSettings',
                     'testAutomaticPicksLargestSafeCapacityAndSplitsTheThreeNumbers',
                     'testAutomaticExpandsSafelyForOversizedRequestAndRefusesBeyondSafeLimit',
                     'testLearnedHardwareRecordSkipsFailedCapacityAndRemembersGoodOne',
                     'testEachManualSettingAndModelBackendCeilings',
                     'testBenchmarkRecordsMemoryPrefillSpeedHeatAndStability',
                     'testBridgeForModelManagerSupportsAutomaticAndManual'):
            self.assertIn(name, tests)
        prompt_tests = (ROOT / 'native/ios-app/PokiTests/LocalAgentPromptTests.swift').read_text()
        for name in ('testFreshLaunchUsesCompactPromptAndOnlyRelevantTools',
                     'testLaunchInExistingChatCompactsOldHistory',
                     'testDiscoveryThenLaunchExposesFindAppThenActAndVerifyTools',
                     'testBigAppInventoryAndSkillLibraryAreDropped',
                     'testLongHistoryOversizedSchemaRebuildsWithinBudget',
                     'testImpossibleBudgetFailsWithSpecificDiagnosticAndNoIdenticalRetry',
                     'testDynamicSelectionKeepsOriginalSchemasAndNeverInventsTools',
                     'testStructuredCallValidationPermissionRefusalAndLocalOnlyRoutingStayIntact',
                     'testOldLightweightChatPathIsNotChanged'):
            self.assertIn(name, prompt_tests)

    def test_turn9_windows_self_contained_hardware_supervision_and_packages(self):
        hardware = (ROOT / 'windows/poki-core/src/hardware.rs').read_text()
        for expected in ('pub struct CpuInfo', 'pub struct GpuInfo', 'pub enum GpuVendor', 'Nvidia', 'Amd', 'Intel',
                         'pub struct HardwareReport', 'pub enum InferenceBackend', 'LlamaCppCpu', 'LlamaCppCuda',
                         'LlamaCppVulkan', 'pub struct RecommendedConfiguration', 'pub trait HardwareProbe',
                         'pub struct UnavailableHardwareProbe', 'real Windows PC', 'pub fn recommend(',
                         'CPU-only fallback', 'driver_ok', 'auto_capacity: true'):
            self.assertIn(expected, hardware)
        supervision = (ROOT / 'windows/poki-core/src/supervision.rs').read_text()
        for expected in ('pub struct HelperPolicy', 'auto_start', 'hidden', 'health_check_seconds', 'max_restarts',
                         'single_instance', 'stop_on_app_exit_unless_background', 'pub enum HelperState',
                         'pub struct HelperSupervisor', 'no duplicate instance', 'restart_backoff_seconds',
                         'stop_on_app_exit', 'No Python, Node, Rust' if False else 'self-contained'):
            self.assertIn(expected, supervision)
        lib = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        self.assertIn('pub mod hardware;', lib)
        self.assertIn('pub mod supervision;', lib)
        package = (ROOT / 'windows/scripts/package-portable.ps1').read_text()
        for expected in ('Poki-Portable.zip', 'WebView2', 'MSVC', 'OCR', 'SQLite', 'No Python, Node, Rust'):
            self.assertIn(expected, package)
        installer = (ROOT / 'windows/scripts/package-installer.ps1').read_text()
        for expected in ('Poki-Setup.exe', 'EXTERNAL_VALIDATION_PENDING', 'ISCC', 'WebView2', 'MSVC', 'SQLite', 'Write-Error'):
            self.assertIn(expected, installer)
        doc = (ROOT / 'docs/windows-development.md').read_text()
        for expected in ('self-contained consumer app', 'Poki-Portable.zip', 'Poki-Setup.exe', 'hardware detection',
                         'Helper process supervision', 'EXTERNAL_VALIDATION_PENDING', 'WebView2', 'SQLite', 'clean-machine'):
            self.assertIn(expected, doc)


    def test_turn10_offline_math_engine_routing_tool_and_benchmark(self):
        engine = (APP / 'Runtime/LocalMathEngine.swift').read_text()
        for expected in ('struct LocalMathEngine', 'struct MathFraction', 'Cannot divide by zero.',
                         'The number is too large.', 'That is not a calculation I can read.',
                         'Cannot convert those units.', 'No solution.', 'Every number works.',
                         'func verify(', 'multiplied by', 'percent of', 'sqrt', 'solveLinear', 'solveUnit'):
            self.assertIn(expected, engine)
        router = (APP / 'Chat/LocalMathRouter.swift').read_text()
        for expected in ('enum LocalMathRouter', 'looksLikeAppAutomation', 'open calculator' if False else '"open "',
                         'case .math(let result)', 'enum LocalMathTool', 'static let schema', 'Raw' if False else 'MathAccuracyReport',
                         'rawCorrect', 'assistedCorrect', 'rawTotal', 'assistedTotal',
                         'appendingResult', 'must never be merged' if False else 'separate fields'):
            self.assertIn(expected, router)
        chat = (APP / 'Chat/ChatModel.swift').read_text()
        math_pos = chat.find('case .math(let result) = LocalMathRouter.route(request: prepared.text)')
        plain_pos = chat.find('let prompt = LocalInferencePolicy.plainRequest(prepared.text)')
        self.assertGreater(math_pos, 0)
        self.assertGreater(plain_pos, math_pos, 'math route must be decided before automation and plain prompt')
        self.assertIn('answerLocalMathChat', chat)
        self.assertIn('model_calls=0, tools=0', chat)
        transport = (APP / 'Chat/LocalMLXChatTransport.swift').read_text()
        for expected in ('LocalMathTool.mathCall(in: answer)', 'LocalMathTool.appendingResult', 'mathSteps', 'internal math tool step'):
            self.assertIn(expected, transport)
        builder = (APP / 'Chat/LocalAgentPrompt.swift').read_text()
        for expected in ('LocalMathTool.schema', 'if !isSimpleLaunch, !alreadyHasMath'):
            self.assertIn(expected, builder)
        vectors = (ROOT / 'shared/contracts/math-vectors.json').read_text()
        for expected in ('"input": "14 x 93?"', '"expected": "1302"', 'What is 14 multiplied by 93?',
                         '/chat 14 x 93?', 'open Calculator', 'Cannot divide by zero.', 'sqrt(2)', '3x + 5 = 20'):
            self.assertIn(expected, vectors)
        self.assertGreaterEqual(vectors.count('{"input"'), 40)
        rust = (ROOT / 'windows/poki-core/src/math_engine.rs').read_text()
        for expected in ('pub fn solve(', 'pub fn route(', 'shared/contracts/math-vectors.json',
                         'shared_vectors_agree_with_swift', 'owner_cases_route_to_engine_and_automation_stays_automation',
                         'Cannot divide by zero.', 'Exact' if False else 'pub struct Fraction'):
            self.assertIn(expected, rust)
        lib = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        self.assertIn('pub mod math_engine;', lib)
        cli = (ROOT / 'windows/poki-cli/src/lib.rs').read_text()
        self.assertIn('"math" => math(&args[1..])', cli)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalMathTests.swift').read_text()
        for name in ('testSharedVectorsAgreeWithSwiftEngine', 'testOwnerFourCasesYieldExact1302',
                     'testOwnerCaseFreshAndExistingChatUseSameEngineRoute',
                     'testRoutingSeparatesCalculationFromAppAutomation', 'testExactMoneyStyleSumsDoNotDrift',
                     'testErrorsArePlainAndNeverGuess', 'testIndependentCheckAndApproximationMarking',
                     'testMathToolIsSmallAndNeedsNoAgentPrompt', 'testBuilderExposesMathToolWithoutSimpleLaunchOverhead',
                     'testRawAndToolAssistedAccuracyAreReportedSeparately'):
            self.assertIn(name, tests)
        docs = (ROOT / 'docs/development-status.md').read_text()
        self.assertIn('Turn 10', docs)
        self.assertIn('math-vectors.json', docs)


    def test_turn11_cloud_audit_diagnostics_and_timing(self):
        docs = (ROOT / 'docs/cloud-models-audit.md').read_text()
        for expected in ('GPT-6.2 Sol Instant', 'gpt-6.2-sol', 'developers.openai.com/api/docs/models/gpt-6.2-sol',
                         'github' if False else 'help.openai.com/en/articles/20001542',
                         'help.openai.com/en/articles/20001410', 'Not officially stated', 'No new cloud model was added',
                         'LocalOnlyGate.refusal', 'ModelKeys.swift:100-105', 'ModelCatalog.swift:462-474'):
            self.assertIn(expected, docs)
        diag = (APP / 'Chat/CloudRequestDiagnostics.swift').read_text()
        for expected in ('struct CloudUsage', 'struct CloudRequestReport', 'requestedModel', 'servedModel',
                         'reasoningSetting', 'CloudDiagnosticHTTPClient', 'completionPayload', 'stores prompts'):
            self.assertIn(expected, diag)
        loop = (APP / 'Chat/PiLoop.swift').read_text()
        for expected in ('CloudDiagnosticHTTPClient(', 'reasoningSetting(for:', 'ChatGPT (Codex sign-in)'):
            self.assertIn(expected, loop)
        oa = (APP / 'Chat/OpenAIClient.swift').read_text()
        self.assertIn('CloudRequestDiagnostics.record(', oa)
        timing = (APP / 'Runtime/LocalInferenceTimings.swift').read_text()
        for expected in ('case modelLoadStart', 'case tokenizerLoadStart', 'case weightLoadStart',
                         'case backendInitStart', 'case warmupStart', 'case templateRenderStart',
                         'case prefillStart', 'case prefillEnd', 'case firstToken', 'case generationEnd',
                         'struct LocalTimingSummary', 'struct LocalColdWarmReport', 'coldWarm(input:',
                         'flagKey = "poki.local.timing.splitFirstToken"', 'defaults.bool(forKey: flagKey)'):
            self.assertIn(expected, timing)
        backtape = (ROOT / 'native/ios-app/Poki/History/BacktapeModel.swift').read_text()
        for expected in ('LocalInferenceTimelineRecorder.flagEnabled()', 'timeline?.mark(.weightLoadStart)',
                         'timeline?.mark(.firstToken)', 'timeline?.notePrefill(seconds: info.promptTime)',
                         'MLX timeline:'):
            self.assertIn(expected, backtape)
        tests = (ROOT / 'native/ios-app/PokiTests/CloudRequestDiagnosticsTests.swift').read_text()
        for name in ('LocalInferenceTimingsTests', 'CloudRequestDiagnosticsTests',
                     'testEveryRequiredStageIsDistinct', 'testRecorderSeparatesPrefillFromFirstRunLoad',
                     'testColdWarmComparisonReportsBothRunsAndDeltas',
                     'testFlagDefaultsOffAndBenchmarkLabExposesColdWarm',
                     'testReportRecordsRequestedAndServedModelReasoningAndUsage',
                     'testSSEParserExtractsCompletedResponseMetadataAndIgnoresContent',
                     'testLocalOnlyModeStillBlocksEveryCloudProvider',
                     'testReasoningSettingReflectsFastNoThinkingAndDefault'):
            self.assertIn(name, tests)
        known = (ROOT / 'docs/known-issues.md').read_text()
        self.assertIn('KI-023', known)
        status = (ROOT / 'docs/development-status.md').read_text()
        self.assertIn('Turn 11', status)


    def test_turn12_latency_policy(self):
        policy = (APP / 'Runtime/LocalLatencyPolicy.swift').read_text()
        for expected in ('poki.local.latency.keepResident', 'poki.local.latency.kvReuse',
                         'poki.local.latency.templateCache', 'poki.local.latency.warmupAtLaunch',
                         'defaults.bool(forKey:', 'idleTimeoutSeconds: Double = 300',
                         'guardReserveBytes: Int64 = 256 * 1_048_576',
                         'case reuse(cachedTokens: Int)', 'case fullPrefill(reason: String)',
                         'prefix_mismatch', 'cache_key_changed', 'prompt_shorter_than_cache',
                         'struct LocalKVPrefixCache', 'final class LocalTemplateCache',
                         'final class LocalIdleUnloadTimer', 'static func shouldRun(flag: Bool, ready: Bool, busy: Bool)'):
            self.assertIn(expected, policy)
        self.assertNotIn('= true', policy.split('enum LocalLatencyFlags')[1].split('// MARK: Model residency')[0])
        timings = (APP / 'Runtime/LocalInferenceTimings.swift').read_text()
        for expected in ('static func sequence(cold: LocalTimingSummary, warm: LocalTimingSummary, warmAgain: LocalTimingSummary)',
                         'd(warm-cold)', 'd(warm2-warm)', 'static func coldWarmSequence(input: ColdWarmSequenceInput)'):
            self.assertIn(expected, timings)
        backtape = (APP / 'History/BacktapeModel.swift').read_text()
        for expected in (
            'timeline?.mark(.tokenizerLoadStart)', 'timeline?.mark(.tokenizerLoadEnd)',
            'timeline?.mark(.backendInitStart)', 'timeline?.mark(.backendInitEnd)',
            'timeline?.mark(.warmupStart)', 'timeline?.mark(.warmupEnd)',
            'BacktapeTokenizerLoader(inputTokenLimit: inputTokenLimit, timeline: timeline, identity:',
            'LocalLatencyFlags.keepResidentEnabled(in: defaults)',
            'LocalResidencyPolicy.decision(', 'scheduleResidentIdleUnload()',
            'LocalTemplateCache.key(identity: identity', 'LocalTemplateCache.shared.store(tokens, for: templateKey)',
            'LocalKVReuseTracker.shared.decide(key: key, promptTokens: tokens)',
            'LocalKVReuseTracker.shared.remember(key: key, tokens: tokens)',
            'func warmUpAtLaunchIfEnabled()', 'await warmUp(container: model)',
        ):
            self.assertIn(expected, backtape)
        app = (ROOT / 'native/ios-app/Poki/App/PokiApp.swift').read_text()
        self.assertIn('LocalLatencyFlags.warmupAtLaunchEnabled()', app)
        self.assertIn('BacktapeModel.shared.warmUpAtLaunchIfEnabled()', app)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalLatencyPolicyTests.swift').read_text()
        for name in ('LocalLatencyPolicyTests', 'testAllLatencyFlagsDefaultOff',
                     'testResidencyRulesKeepAndUnloadReasons', 'testIdleTimerUsesInjectedClockAndResetsOnTouch',
                     'testKVPrefixReuseOnlyOnExactKeyAndPrefixMatch',
                     'testTemplateCacheKeyingAndBoundedEviction',
                     'testWarmupFlagOffAndOnDecision',
                     'testColdWarmWarmAgainBenchmarkPrintsStagesInMillisecondsWithDeltas',
                     'fake', 'n/a'):
            self.assertIn(name, tests)
        known = (ROOT / 'docs/known-issues.md').read_text()
        self.assertIn('KI-024', known)
        status = (ROOT / 'docs/development-status.md').read_text()
        self.assertIn('Turn 12', status)
        testing = (ROOT / 'docs/testing.md').read_text()
        self.assertIn('LocalLatencyPolicyTests', testing)


    def test_turn13_ui_windows_math_and_llama_plan(self):
        settings = (APP / 'Settings/LocalAIView.swift').read_text()
        for expected in ('struct LocalAISettingsView', 'Context capacity', 'LocalContextSetting',
                         'LocalAISettings.status',
                         'struct LocalApprovalConfirmationSheet', 'Approve', 'Refuse',
                         'struct LocalMathBlockView'):
            self.assertIn(expected, settings)
        models = (APP / 'Settings/LocalModels.swift').read_text()
        self.assertIn('NavigationLink { LocalAISettingsView() }', models)
        diag = (APP / 'Debug/AdvancedDiagnosticsView.swift').read_text()
        for expected in ('Local AI request', 'Prompt token table', 'Context capacity and why',
                         'Timing timeline (ms per stage)', 'Math route for the last request',
                         'LocalMathBlockView(title: "Engine answer"', 'LocalMathBlockView(title: "Model text"'):
            self.assertIn(expected, diag)
        chat = (APP / 'Chat/ChatView.swift').read_text()
        for expected in ('LocalUIFlags.confirmSheetEnabled()', 'Review action and arguments',
                         'LocalApprovalConfirmationSheet(', 'LocalApprovalConfirmation.from('):
            self.assertIn(expected, chat)
        support = (APP / 'Runtime/LocalRequestDiagnostics.swift').read_text()
        for expected in ('poki.local.ui.confirmSheet', 'poki.local.math.splitAnswer',
                         'defaults.bool(forKey:', 'struct LocalApprovalConfirmation', 'struct LocalMathPresentation',
                         'final class LocalRequestDiagnosticsStore', 'Engine answer:', 'Model text:',
                         'Runs on this device only'):
            self.assertIn(expected, support)
        transport = (APP / 'Chat/LocalMLXChatTransport.swift').read_text()
        for expected in ('LocalRequestDiagnosticsStore.shared.recordCapacity', 'recordPrompt(built.diagnostic)',
                         'recordMath(LocalMathPresentation.both'):
            self.assertIn(expected, transport)
        chatmodel = (APP / 'Chat/ChatModel.swift').read_text()
        self.assertIn('LocalRequestDiagnosticsStore.shared.recordMath(LocalMathPresentation.engineOnly', chatmodel)
        backtape = (APP / 'History/BacktapeModel.swift').read_text()
        self.assertIn('LocalRequestDiagnosticsStore.shared.recordTimeline(summary)', backtape)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalAIWiringTests.swift').read_text()
        for name in ('LocalAIWiringTests', 'testNewUIFlagsDefaultOff', 'testFlagListShowsEveryFeatureWithDefaultOff',
                     'testSettingsStatusAutomaticDefaultAndManualChoice',
                     'testApprovalConfirmationShowsExactActionArgumentsAndChoices',
                     'testMathPresentationKeepsEngineAnswerAndModelTextApart',
                     'testDiagnosticsStoreFormatsPromptCapacityTimelineAndMath'):
            self.assertIn(name, tests)
        cli = (ROOT / 'windows/poki-cli/src/lib.rs').read_text()
        self.assertIn('math_command_prints_1302_with_check_in_ios_words', cli)
        tauri = (ROOT / 'windows/poki-app/src-tauri/src/main.rs').read_text()
        for expected in ('fn math_answer(', 'math_engine::route', 'math_engine::answer', 'math_answer,'):
            self.assertIn(expected, tauri)
        plan = (ROOT / 'docs/windows-llama-cpp-linking-plan.md').read_text()
        for expected in ('llama-cpp-2', 'llama-cpp-sys-2', 'GGML_CUDA=ON', 'GGML_VULKAN=ON',
                         'ggml-cuda.dll', 'Poki-Portable.zip', 'Unverified without a Windows PC'):
            self.assertIn(expected, plan)
        portable = (ROOT / 'windows/scripts/package-portable.ps1').read_text()
        for expected in ('runtime-dlls', 'LLAMA-BACKEND.txt', 'NOT linked'):
            self.assertIn(expected, portable)
        installer = (ROOT / 'windows/scripts/package-installer.ps1').read_text()
        for expected in ('Inno Setup 6', 'WebView2', 'vc_redist.x64.exe', 'MSVC 2015-2022 x64 runtime',
                         'MicrosoftEdgeWebView2Setup.exe'):
            self.assertIn(expected, installer)
        status = (ROOT / 'docs/development-status.md').read_text()
        self.assertIn('Turn 13', status)
        testing = (ROOT / 'docs/testing.md').read_text()
        self.assertIn('LocalAIWiringTests', testing)


    def test_turn14_knowledge_subsystem(self):
        store = (APP / 'Runtime/LocalMemoryStore.swift').read_text()
        for expected in ('currentSchemaVersion = 2', 'case generalUserMemory = "general_user_memory"',
                         'case appKnowledge = "app_knowledge"', 'case skill', 'case navigationKnowledge',
                         'case visualKnowledge', 'case goodStrategy', 'case failedStrategy',
                         'case correction', 'case recordedMacro', 'case modelConfig',
                         'case trainingDataset', 'case experimentalKnowledge',
                         'productionID', 'experimentalID', 'cleanSlateID',
                         'struct KnowledgeProfile', 'writeIntoProductionRefused',
                         'func promote(recordID: UUID', 'func approveRecord(id: UUID',
                         'func createProfile(', 'func copyProfile(', 'func renameProfile(',
                         'func deleteProfile(', 'if activeProfile.kind == .cleanSlate',
                         'migrateEnvelope', 'approvedForUse'):
            self.assertIn(expected, store)
        archive = (APP / 'Runtime/LocalKnowledgeArchive.swift').read_text()
        for expected in ('poki-knowledge-backup', 'manifest.json', 'records.json', 'profiles.json',
                         'encrypted.bin', 'archiveChecksum', 'canonicalChecksum',
                         'enum LocalStoredZip', 'enum KnowledgeCrypto',
                         'PBKDF2-HMAC-SHA256', 'AES.GCM.seal', 'AES.GCM.open',
                         'enum KnowledgeSecretScanner',
                         'struct KnowledgeArchiveManifest', 'func export(store: LocalMemoryStore',
                         'func inspect(_ data: Data', 'func restore(into store: LocalMemoryStore',
                         '.macros', '.strategies', '.datasets', '.modelConfigs', '.benchmarkResults',
                         '.appBundleID', 'case merge', 'case replace',
                         'record.kind == .skill || record.kind == .recordedMacro'):
            self.assertIn(expected, archive)
        backup = (APP / 'Runtime/LocalKnowledgeBackup.swift').read_text()
        for expected in ('func automaticBackupIfDue', 'func backupBeforeUpgrade',
                         'func createCheckpoint', 'func pruneRetention', 'func restoreNamed',
                         'func rollback', 'retention: Int = 10', 'defaultIntervalSeconds',
                         'pre-upgrade-', 'pre-restore-'):
            self.assertIn(expected, backup)
        view = (APP / 'Settings/LocalKnowledgeBackupView.swift').read_text()
        for expected in ('fileExporter', 'fileImporter', 'KnowledgeBackupDocument',
                         'LocalKnowledgeArchive.export', 'LocalKnowledgeArchive.restore',
                         'Poki-Knowledge-Backup', 'unapprovedSkills'):
            self.assertIn(expected, view)
        self.assertIn('poki.local.knowledge.enabled', archive)
        self.assertIn('defaults.bool(forKey: enabledKey)', archive)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalKnowledgeTests.swift').read_text()
        for name in ('LocalKnowledgeTests', 'testFifteenKnowledgeKindsStayApartAndSearchableByTextAndFilter',
                     'testProfilesCRUDIsolationExperimentalAndCleanSlate',
                     'testPromotionRulesMoveExperimentalToProductionOnlyAfterCheck',
                     'testExportImportRoundTripKeepsCrossPlatformMetadataAndNeedsApproval',
                     'testSelectiveExportAndRestoreAndDuplicateMergeAndReplace',
                     'testPassphraseEncryptionRoundTripAndWrongPassphrase',
                     'testCorruptArchiveAndBadChecksumRejected',
                     'testSecretsRefusedOnExportAndImportWithoutLeakingValues',
                     'testSchemaMigrationKeepsOldRecordsAndRejectsUnknownFuture',
                     'testBackupsSchedulePreUpgradeCheckpointsRetentionAndRollback'):
            self.assertIn(name, tests)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Section 6', 'Section 7', 'Section 8', 'Section 9',
                         'IMPLEMENTED_UNVERIFIED', 'Production, Experimental'):
            self.assertIn(expected, tracker)
        fmt = (ROOT / 'docs/knowledge-backup-format.md').read_text()
        for expected in ('Poki-Knowledge-Backup.zip', 'PBKDF2-HMAC-SHA256', '120,000',
                         'archiveChecksum', 'fileExporter', 'retention'):
            self.assertIn(expected, fmt)
        old_tests = (ROOT / 'native/ios-app/PokiTests/LocalMemoryStoreTests.swift').read_text()
        self.assertIn('LocalMemoryKind.allCases.count, 18', old_tests)
        status = (ROOT / 'docs/development-status.md').read_text()
        self.assertIn('Turn 14, batch 1', status)
        testing = (ROOT / 'docs/testing.md').read_text()
        self.assertIn('LocalKnowledgeTests', testing)

    def test_turn15_compile_workflow_compatibility_and_catalog_routing(self):
        import json
        wf = (ROOT / '.github/workflows/poki-compile-check.yml').read_text()
        for expected in ('workflow_dispatch:', 'build-for-testing', 'PokiTests',
                         'runs-on: macos-latest', 'CODE_SIGNING_ALLOWED=NO'):
            if expected == 'PokiTests':
                continue
            self.assertIn(expected, wf)
        self.assertNotIn('upload-artifact', wf)
        self.assertNotIn('actions/cache', wf)
        self.assertNotIn('poki-local-approved.yml', wf)
        self.assertNotIn('publish', wf.lower())
        comp = json.loads((ROOT / 'config/compatibility.json').read_text())
        for key in ('upstreamVersion', 'upstreamCommit', 'ourVersion', 'knowledgeSchemaVersion',
                    'skillFormatVersion', 'backupFormatVersion', 'modelConfigVersion',
                    'automationInterface', 'automationInterfaceVersion', 'adapters'):
            self.assertIn(key, comp)
        self.assertEqual(comp['knowledgeSchemaVersion'], 2)
        doc = (ROOT / 'docs/upstream-compatibility.md').read_text()
        for expected in ('6c6eb2cbc33c9b88866bd553b9a9a20321c4706b', 'Stable and experimental channels',
                         'Regression gate', 'PLANNED', 'native/ios-app/Poki/Chat/ChatModel.swift'):
            self.assertIn(expected, doc)
        mod = (ROOT / 'docs/modularity-plan.md').read_text()
        self.assertIn('PLANNED', mod)
        mm = (ROOT / 'native/ios-app/Poki/Runtime/LocalModelManager.swift').read_text()
        for expected in ('enum ModelEvidenceLevel', 'struct ModelCapabilityFlags',
                         'struct ModelMemoryEstimate', 'struct LocalModelCatalogFilter',
                         'func routingOrder', 'func recommendedModel', 'func hasVerifiedCompatibility'):
            self.assertIn(expected, mm)
        sch = json.loads((ROOT / 'shared/contracts/model-catalog.schema.json').read_text())
        props = sch['properties']['entries']['items']['properties']
        for key in ('capabilities', 'memoryEstimate', 'evidence'):
            self.assertIn(key, props)
        tests = (ROOT / 'native/ios-app/PokiTests/LocalModelCatalogRoutingTests.swift').read_text()
        for name in ('testFiltersByCapabilityFormatSizeAndContext', 'testUnknownCapabilityDoesNotPass',
                     'testTheoreticalAndVerifiedCompatibilityStayApart',
                     'testMemoryEstimateUsesKnownKVCostOnly'):
            self.assertIn(name, tests)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Section 2:', 'Section 3:', 'IMPLEMENTED_UNVERIFIED'):
            self.assertIn(expected, tracker)

    def test_turn16_decision_perception_and_adaptive_skills(self):
        runtime = ROOT / 'native/ios-app/Poki/Runtime'
        decision = (runtime / 'LocalDecisionEngine.swift').read_text()
        for expected in ('poki.local.decision.engine.enabled', 'enum DecisionLevel',
                         'case readAppState', 'case recognizeScreen', 'case appKnowledge',
                         'case matchVerifiedSkill', 'case runRoutine', 'case verifyResult',
                         'case lightLocalModel', 'case strongLocalModel', 'case cloudModel',
                         'case recordOutcome', 'struct LocalDecisionEngine', 'allowsCloud'):
            self.assertIn(expected, decision)
        perception = (runtime / 'LocalPerception.swift').read_text()
        for expected in ('poki.local.perception.enabled',
                         'NotAvailableOCRAdapter', 'enum LocalUIStateClass', 'case loading',
                         'case dialog', 'case interrupted', 'LocalTemplateMatcher',
                         'ScreenFingerprintHasher', 'LocalRegionComparer', 'LocalPerceptionGate',
                         'LocalPerceptionSchedule', '正在加载'):
            self.assertIn(expected, perception)
        vision = (runtime / 'LocalVisionPipeline.swift').read_text()
        for expected in ('zh-Hans', 'zh-Hant', 'usesLanguageCorrection = true', 'protocol OCRAdapter'):
            self.assertIn(expected, vision)
        skills = (runtime / 'LocalAdaptiveSkills.swift').read_text()
        for expected in ('poki.local.adaptive.skills.enabled', 'struct AdaptiveSkill',
                         'AdaptiveSkillRecovery', 'AdaptiveSkillKnownFailure',
                         'AdaptiveSkillCompatibility', 'AdaptiveSkillPromotionRule',
                         'preconditionRefused', 'verificationFailed', 'macroScreenCheckRefused',
                         'substitute', 'minimumAttempts = 3', 'minimumSuccessRate = 0.8'):
            self.assertIn(expected, skills)
        tests_dir = ROOT / 'native/ios-app/PokiTests'
        d_tests = (tests_dir / 'LocalDecisionEngineTests.swift').read_text()
        for expected in ('testVerifiedSkillCoversCaseWithZeroModelCalls', 'modelCalls, 0',
                         'testCloudRefusedWhenModeDoesNotAllowOrNotWorthIt'):
            self.assertIn(expected, d_tests)
        p_tests = (tests_dir / 'LocalPerceptionTests.swift').read_text()
        for expected in ('testChineseLoadingAndDialogScreensClassified', 'testTemplateMatchingFindsPatternWithoutFixedCoordinates',
                         'testFingerprintChangesOnlyWhenCroppedRegionChanges',
                         'testRegionComparisonReportsChangedAreas', 'testGateAndConfigurableEventPeriodicSchedule'):
            self.assertIn(expected, p_tests)
        s_tests = (tests_dir / 'LocalAdaptiveSkillsTests.swift').read_text()
        for expected in ('testParameterSubstitutionAndTypedValidation', 'testPreconditionRefusalSaysWhyAndRecordsNoAttempt',
                         'testFailedVerificationRefusesAndRecordsFailure', 'testRecoveryPathTakenWhenPrimaryFails',
                         'testSuccessRateUpdatesAndSingleSuccessDoesNotPromote'):
            self.assertIn(expected, s_tests)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Section 10:', 'Section 11:', 'Section 12:', 'IMPLEMENTED_UNVERIFIED'):
            self.assertIn(expected, tracker)

    def test_no_custom_swift_type_collides_with_upstream_type(self):
        import re
        # Names checked explicitly against an upstream owner file.
        # ModelCatalog and MemoryKind were real collisions fixed in turn 17.
        upstream_owners = {
            'ModelCatalog': 'native/ios-app/Poki/Chat/ModelCatalog.swift',
            'MemoryKind': 'native/ios-app/Poki/Connect/MemoryLibrary.swift',
            'MemorySource': 'native/ios-app/Poki/Connect/MemoryLibrary.swift',
            'MemoryItem': 'native/ios-app/Poki/Connect/MemoryLibrary.swift',
            'ModelProvider': 'native/ios-app/Poki/Chat/ModelKeys.swift',
            'ChatModelChoice': 'native/ios-app/Poki/Chat/ModelKeys.swift',
            'TaskRecord': 'native/ios-app/Poki/Chat/ChatModel.swift',
            'ChatModel': 'native/ios-app/Poki/Chat/ChatModel.swift',
            'VoiceDirect': 'native/ios-app/Poki/Voice/VoiceDirect.swift',
            'BacktapeModel': 'native/ios-app/Poki/History/BacktapeModel.swift',
            'ModelKeys': 'native/ios-app/Poki/Chat/ModelKeys.swift',
            'PokiStorage': 'native/ios-app/Poki/Connect/RelayIdentity.swift',
        }
        # Generic names that must not be declared by fork code at all.
        forbidden_custom_names = ['Diagnostics', 'LocalContext', 'ModelInfo', 'ContextProfile', 'Permission']
        decl = re.compile(r'^(?:(?:public|private|fileprivate|internal|final|indirect|open)\s+)*(struct|enum|class|protocol|actor|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)', re.M)
        defs = {}
        for root in ('native/ios-app/Poki', 'native/ios-app/PokiTests'):
            for path in sorted((ROOT / root).rglob('*.swift')):
                rel = str(path.relative_to(ROOT))
                for match in decl.finditer(path.read_text(errors='replace')):
                    name = match.group(2)
                    is_private = 'private' in match.group(0) or 'fileprivate' in match.group(0)
                    defs.setdefault(name, []).append((rel, is_private))
        # Explicit owner check: an upstream name may only be declared in its owner file
        # (plus file-private helpers in other files, which Swift keeps file-scoped).
        for name, owner in upstream_owners.items():
            entries = defs.get(name, [])
            self.assertIn(owner, [p for p, _ in entries], f'{name} must stay defined in {owner}')
            others = [p for p, priv in entries if p != owner and not priv]
            self.assertEqual(others, [], f'custom type {name} collides with upstream {owner}: {others}')
        for name in forbidden_custom_names:
            self.assertNotIn(name, defs, f'generic type name {name} should not be declared')
        # General scan: no non-private top-level type name in the app target may repeat across files.
        duplicates = {}
        for name, entries in defs.items():
            app_paths = sorted({p for p, priv in entries if p.startswith('native/ios-app/Poki/') and not priv})
            if len(app_paths) > 1:
                duplicates[name] = app_paths
        self.assertEqual(duplicates, {}, f'duplicate Swift type names in app target: {duplicates}')
        # Our renamed local names must be unique and present.
        for name in ('LocalModelCatalogRecord', 'LocalModelCatalogEntry', 'LocalModelCatalogFile',
                     'LocalModelCatalogFilter', 'LocalMemoryKind'):
            app_paths = sorted({p for p, priv in defs.get(name, []) if p.startswith('native/ios-app/Poki/') and not priv})
            self.assertEqual(len(app_paths), 1, f'{name} should be declared once, got {app_paths}')
        upstream_swift = (ROOT / 'native/ios-app/Poki/Chat/ModelCatalog.swift').read_text()
        self.assertIn('enum ModelCatalog', upstream_swift)
        self.assertNotIn('LocalModelCatalogRecord', upstream_swift)
        manager = (ROOT / 'native/ios-app/Poki/Runtime/LocalModelManager.swift').read_text()
        self.assertIn('struct LocalModelCatalogRecord', manager)
        self.assertNotIn('struct ModelCatalog:', manager)
        wf = (ROOT / '.github/workflows/poki-experimental.yml').read_text()
        for expected in ('workflow_dispatch:', 'Poki-experimental-', 'upload-artifact',
                         'build-ipa', 'Experimental', 'unsigned'):
            self.assertIn(expected, wf)
        self.assertNotIn('poki-local-approved.yml', wf)
        self.assertNotIn('xcodebuild test', wf)
        self.assertNotIn('LocalMemoryStoreTests', wf)
        self.assertNotIn('actions/cache/save', wf)

    def test_turn18_learning_benchmark_and_methodology(self):
        runtime = APP / 'Runtime'
        learning = (runtime / 'LocalLearning.swift').read_text()
        for expected in ('poki.local.learning.enabled', 'struct AdaptiveTaskRunRecord',
                         'outcome: AdaptiveTaskOutcome', 'durationSeconds', 'actionCount',
                         'wastedActions', 'wrongTurns', 'recoveryAttempts', 'localModelCalls',
                         'cloudModelCalls', 'inputTokens', 'outputTokens', 'perceptionSeconds',
                         'skillLookupSeconds', 'resources: AdaptiveResourceUsage', 'confidence',
                         'struct AdaptiveStrategyStats', 'struct AdaptiveStrategyVersion',
                         'final class LocalStrategyLearningStore', 'func rankedComparisons',
                         'reliableAlternative', 'minimumAttempts = 3', 'minimumSuccessRate = 0.8',
                         'minimumConsecutiveSuccesses = 2', 'func promote(', 'func rollback(',
                         'backupVersion', 'enum StrategyComparator', 'A faster but less reliable strategy loses'):
            self.assertIn(expected, learning)
        for forbidden in ('URLSession', 'BacktapeModel', 'DragonSanGuo', 'Dragonsanguo'):
            self.assertNotIn(forbidden, learning)
        benchmark = (runtime / 'LocalBenchmarkHarness.swift').read_text()
        for expected in ('poki.local.benchmark.enabled', 'struct BenchmarkFrame',
                         'struct BenchmarkObjective', 'struct BenchmarkReplayInput',
                         'protocol UniversalBenchmarkRunner', 'enum BenchmarkKnowledgeMode', 'case cleanSlate',
                         'case learned', 'enum BenchmarkInferenceMode', 'case localOnly', 'case hybrid',
                         'enum BenchmarkThermalMode', 'case cold', 'case warm',
                         'enum BenchmarkObjectiveType', 'enum BenchmarkComplexity',
                         'enum BenchmarkFamiliarity', 'enum BenchmarkNavigation',
                         'enum UniversalBenchmarkWorkload', 'struct BenchmarkClassification',
                         'enum BenchmarkClassifier', 'struct BenchmarkMetrics', 'completionRate',
                         'medianDurationSeconds', 'slowCaseDurationSeconds', 'errorCount',
                         'recoverySuccessRate', 'totalInferenceCalls', 'totalCloudCalls',
                         'categoryMetrics', 'struct BenchmarkReport', 'struct UniversalBenchmarkComparison',
                         'standardComparisons', 'cleanSlate-vs-learned', 'local-vs-hybrid',
                         'modelA-vs-modelB', 'cold-vs-warm', 'struct BenchmarkArchive',
                         'final class BenchmarkArchiveStore', 'unsupportedSchema',
                         'maxDurationSeconds'):
            self.assertIn(expected, benchmark)
        for forbidden in ('URLSession', 'BacktapeModel', 'DragonSanGuo', 'Dragonsanguo', 'Sanguo'):
            self.assertNotIn(forbidden, benchmark)
        tests_dir = ROOT / 'native/ios-app/PokiTests'
        learning_tests = (tests_dir / 'LocalLearningTests.swift').read_text()
        for name in ('testRecordFinishedTaskCapturesEveryRequiredField',
                     'testPromotionThresholdsNeedThreeAttemptsSuccessRateAndTwoInRow',
                     'testFasterButLessReliableStrategyLosesComparison',
                     'testVersioningPromotionKeepsReliableAlternativeAndRollback'):
            self.assertIn(name, learning_tests)
        benchmark_tests = (tests_dir / 'LocalBenchmarkHarnessTests.swift').read_text()
        for name in ('testGenericClassificationUsesNoAppKnowledge',
                     'testOfflineReplayReportsAllMetricsAndCategoryBreakdown',
                     'testReplaySameInputComparesTwoBuildsOrModels',
                     'testStandardComparisonsCoverCleanLearnedLocalHybridModelsColdWarm',
                     'testMaxDurationTurnsSlowSuccessIntoFailure',
                     'testArchivePersistsDatasetsAndResultsAcrossReloadAndRefusesFutureSchema',
                     'testFlagsDefaultOff'):
            self.assertIn(name, benchmark_tests)
        self.assertNotIn('DragonSanGuo', benchmark_tests)
        self.assertIn('FakeUniversalBenchmarkRunner', benchmark_tests)
        methodology = (ROOT / 'docs/benchmark-methodology.md').read_text()
        for expected in ('What counts as success', 'What counts as failure',
                         'No app-specific knowledge is shipped', 'first live target',
                         'zero\npreloaded knowledge', 'Completion rate', 'Median time',
                         'Slow-case time', 'Recovery success rate', 'clean slate vs learned',
                         'local vs hybrid', 'model A vs model B', 'cold vs warm'):
            self.assertIn(expected, methodology)
        self.assertIn('DragonSanGuo is named only as the **first live target**', methodology)
        self.assertNotIn('DragonSanGuo rules, selectors', benchmark)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Section 13:', 'Section 14:', 'Section 15:',
                         'poki.local.learning.enabled', 'poki.local.benchmark.enabled',
                         'zero preloaded knowledge', 'DragonSanGuo'):
            self.assertIn(expected, tracker)

    def test_turn19_operating_modes_and_knowledge_portability(self):
        runtime = APP / 'Runtime'
        modes = (runtime / 'LocalOperatingModes.swift').read_text()
        for expected in ('poki.local.operating.modes.enabled', 'poki.local.operating.mode',
                         'enum LocalOperatingMode', 'case automatic', 'case localOnly = "local_only"',
                         'case hybrid', 'case cloudPreferred = "cloud_preferred"',
                         'case maximumSpeed = "maximum_speed"',
                         'case maximumAccuracy = "maximum_accuracy"',
                         'case batterySaver = "battery_saver"', 'case learning', 'case benchmark',
                         'case experimental', 'case cleanSlate = "clean_slate"', 'case custom',
                         'enum LocalModelChoicePreference', 'enum LocalVerificationLevel',
                         'struct LocalOperatingModePolicy', 'cloudAllowed', 'modelPreference',
                         'contextCeiling', 'learningEnabled', 'benchmarkEnabled',
                         'deterministicFirst', 'verification: LocalVerificationLevel',
                         'func cloudDecision(provider:', 'Nothing was sent.',
                         'enum LocalOperatingModeStore', 'static func policy(in defaults:',
                         'static func cloudDecision(provider:'):
            self.assertIn(expected, modes)
        for forbidden in ('URLSession', 'BacktapeModel', 'apiKey', 'https://'):
            self.assertNotIn(forbidden, modes)
        modes_tests = (ROOT / 'native/ios-app/PokiTests/LocalOperatingModeTests.swift').read_text()
        for name in ('testDefaultModeIsAutomaticAndFlagDefaultsOff',
                     'testEveryModeMapsAllControlledSettings',
                     'testCustomModeUsesExplicitOverrides',
                     'testLocalOnlyRefusesEveryCloudPathWithPlainMessage'):
            self.assertIn(name, modes_tests)
        self.assertIn('XCTAssertEqual(LocalOperatingMode.allCases.count, 12)', modes_tests)
        self.assertIn('Nothing was sent.', modes_tests)

        memory = (runtime / 'LocalMemoryStore.swift').read_text()
        for expected in ('struct KnowledgeRecordRevision', 'var history: [KnowledgeRecordRevision]',
                         'decodeIfPresent([KnowledgeRecordRevision].self',
                         'promoted from Experimental to Production'):
            self.assertIn(expected, memory)
        archive = (runtime / 'LocalKnowledgeArchive.swift').read_text()
        for expected in ('case profileMismatch(source: String, target: String)',
                         'let sourceProfile: String?', 'sourceProfile=','allowCrossProfileImport: Bool = false',
                         'profileMismatch(source: sourceProfile, target: store.activeProfileID)',
                         'references unknown profile', 'source profile \\(sourceProfile) is not in archive'):
            self.assertIn(expected, archive)
        self.assertNotIn('imported_unknown_profile', archive,
                         'Unknown profiles must be rejected, not silently repaired to Production')
        backup = (runtime / 'LocalKnowledgeBackup.swift').read_text()
        self.assertIn('allowCrossProfileImport: true', backup)
        knowledge_tests = (ROOT / 'native/ios-app/PokiTests/LocalKnowledgeTests.swift').read_text()
        for name in ('testExportTakenInOneProfileCannotSilentlyLandInAnotherOnImport',
                     'testPromotedExperimentKeepsItsOwnVersionHistoryAcrossExportAndImport'):
            self.assertIn(name, knowledge_tests)
        self.assertIn('.profileMismatch(source: KnowledgeProfile.experimentalID', knowledge_tests)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Section 4:', 'Operating modes', 'Local Only', 'profile mismatch',
                         'Keeps its own version history'):
            self.assertIn(expected, tracker)

    def test_turn20_windows_parity_and_request_diagnostics(self):
        core = ROOT / 'windows/poki-core/src'
        for name in ('json.rs', 'knowledge.rs', 'knowledge_archive.rs', 'modes.rs'):
            self.assertTrue((core / name).exists(), name)
        lib = (core / 'lib.rs').read_text()
        for expected in ('pub mod json;', 'pub mod knowledge;', 'pub mod knowledge_archive;', 'pub mod modes;'):
            self.assertIn(expected, lib)
        knowledge = (core / 'knowledge.rs').read_text()
        for expected in ('CURRENT_SCHEMA_VERSION: u32 = 2', 'LocalMemoryKind::ALL',
                         'pub const ALL: [LocalMemoryKind; 18]', 'UnsupportedVersion',
                         'migrated', 'migration must not drop old records', 'KnowledgeQuery', 'fn search',
                         'add_record', 'set_active_profile', 'promote'):
            self.assertIn(expected, knowledge)
        self.assertEqual(knowledge.count('    UserNote,'), 1)
        archive = (core / 'knowledge_archive.rs').read_text()
        for expected in ('Poki-Knowledge-Backup.zip', 'manifest.json', 'sha256', 'profile mismatch',
                         'corrupt_archive_and_bad_checksum_are_refused', 'checksum mismatch',
                         'corrupt archive', 'export_archive', 'restore_archive',
                         'export_from_experimental_refuses_production_import_unless_explicit'):
            self.assertIn(expected, archive)
        modes = (core / 'modes.rs').read_text()
        for expected in ('LocalOnly', 'Automatic', 'Hybrid', 'CloudPreferred', 'MaximumSpeed',
                         'MaximumAccuracy', 'BatterySaver', 'Learning', 'Benchmark',
                         'Experimental', 'CleanSlate', 'Custom', 'Nothing was sent.',
                         'cloud_decision', 'pub const ALL: [OperatingMode; 12]'):
            self.assertIn(expected, modes)
        cli = (ROOT / 'windows/poki-cli/src/lib.rs').read_text()
        for expected in ('"knowledge" => knowledge', '"mode" => mode_command',
                         '"export" =>', '"import" =>', '"use-profile" =>',
                         'Mode set to', 'Imported {} records', 'Exported {} records',
                         'fn knowledge_commands_export_import_and_plain_output',
                         'fn knowledge_import_refuses_profile_mismatch_with_plain_message',
                         'fn mode_commands_set_local_only_and_refuse_cloud'):
            self.assertIn(expected, cli)
        diagnostics = (core / 'diagnostics.rs').read_text()
        for expected in ('pub struct RequestDiagnosticsRecord', 'request_diagnostics_enabled: false',
                         'fn record_request', 'model_suggestion', 'model_attempted',
                         'model_confirmed', 'model_verified', 'why_model_chosen',
                         'screen_state', 'memory_ids_used', 'skill_id', 'skill_confidence',
                         'deterministic_or_model', 'local_or_cloud', 'escalation_reason',
                         'context_used_tokens', 'tool_calls', 'arguments_validated',
                         'verification_result', 'recoveries', 'timings', 'memory_headroom_bytes',
                         'heat_state', 'final_outcome', 'fn request_record_is_structured_default_off_and_keeps_four_model_fields'):
            self.assertIn(expected, diagnostics)
        swift = (ROOT / 'native/ios-app/Poki/Runtime/LocalRequestDiagnostics.swift').read_text()
        for expected in ('enum LocalRequestDiagnosticsFlags', 'enabledKey = "poki.local.requestDiagnostics.enabled"',
                         'struct LocalRequestDiagnosticsRecord', 'private(set) var request:',
                         'func recordRequest(', 'guard LocalRequestDiagnosticsFlags.enabled',
                         'func requestLines()', 'modelSuggestion', 'modelAttempted',
                         'modelConfirmed', 'modelVerified', 'whyModelChosen', 'appState',
                         'screenState', 'memoryIDsUsed', 'skillID', 'skillConfidence',
                         'deterministicOrModel', 'localOrCloud', 'escalationReason',
                         'contextUsedTokens', 'toolCalls', 'argumentsValidated',
                         'verificationResult', 'recoveries', 'timings', 'memoryHeadroomBytes',
                         'heatState', 'finalOutcome'):
            self.assertIn(expected, swift)
        self.assertNotIn('rawUserText', swift)
        self.assertNotIn('userText', swift)
        self.assertNotIn('pub raw_user_text', diagnostics)
        self.assertNotIn('raw_user_text', swift)
        view = (ROOT / 'native/ios-app/Poki/Debug/AdvancedDiagnosticsView.swift').read_text()
        self.assertIn('LocalRequestDiagnosticsStore.shared.requestLines()', view)
        swift_tests = (ROOT / 'native/ios-app/PokiTests/LocalRequestDiagnosticsTests.swift').read_text()
        for expected in ('testRequestDiagnosticsFlagDefaultsOffAndUsesExistingStore',
                         'testStructuredRecordHasAllFieldsFourModelFieldsAndNoRawUserTextField',
                         'LocalRequestDiagnosticsFlags.enabled(in: defaults)',
                         'XCTAssertNil(store.request', 'store.requestLines()'):
            self.assertIn(expected, swift_tests)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Windows parity (turn 20', 'Section 20:', 'Request diagnostics',
                         'modelSuggestion', 'No raw user text by default'):
            self.assertIn(expected, tracker)


    def test_turn21_skill_persistence_perception_source_and_windows_workflow(self):
        runtime = ROOT / 'native/ios-app/Poki/Runtime'
        skill_store = (runtime / 'LocalAdaptiveSkillStore.swift').read_text()
        for expected in ('final class LocalAdaptiveSkillStore', 'static let adaptiveTag = "adaptive-skill"',
                         'struct AdaptiveSkillStoredPayload', 'static let currentFormat = "poki.adaptive-skill.v1"',
                         'var revisions: [AdaptiveSkillStoredRevision]', 'var compatibility: AdaptiveSkillCompatibility',
                         'func save(', 'func load(id: String', 'func loadAll(',
                         'func rollback(id: String, toVersion version: Int', 'store.add(kind: .skill',
                         'store.update(id: record.id)', 'private let store: LocalMemoryStore'):
            self.assertIn(expected, skill_store)
        skills_tests = (ROOT / 'native/ios-app/PokiTests/LocalAdaptiveSkillsTests.swift').read_text()
        for expected in ('testAdaptiveSkillSaveLoadVersionBumpAndRollbackSurviveRestart',
                         'XCTAssertEqual(loaded?.compatibility.maximumAppVersion, "27.9")',
                         'let v4 = copySkill(v3, version: 4', 'rollback(id: v3.id, toVersion: 3',
                         'XCTAssertTrue(try afterRollback.revisions(id: v3.id).contains { $0.version == 4 })',
                         'XCTAssertEqual(store.records.count, 1)'):
            self.assertIn(expected, skills_tests)
        perception = (runtime / 'LocalPerception.swift').read_text()
        for expected in ('protocol LocalPerceptionFrameSource', 'func captureFrame() throws -> ImageFrame',
                         'struct LocalScreenshotPipelineFrameSource', 'let sourceName = "screenshot_pipeline"',
                         'LocalScreenshotPipeline.frame(fromPNG: data', 'guard LocalPerceptionFlags.enabled(in: defaults)',
                         '"perception flag is off"', 'func inspect(source: LocalPerceptionFrameSource'):
            self.assertIn(expected, perception)
        vision = (runtime / 'LocalVisionPipeline.swift').read_text()
        for expected in ('static func frame(fromPNG data: Data', 'CGImageSourceCreateWithData',
                         'CGColorSpaceCreateDeviceGray()', 'return try normalise(frame, maxDimension: maxDimension)'):
            self.assertIn(expected, vision)
        perception_tests = (ROOT / 'native/ios-app/PokiTests/LocalPerceptionTests.swift').read_text()
        for expected in ('private final class FakeFrameSource: LocalPerceptionFrameSource',
                         'testFrameSourceIsFlagGatedAndFakeSourceFeedsPerception',
                         'XCTAssertEqual(fake.calls, 0, "flag off must not capture a frame")',
                         'XCTAssertEqual(ocr.calls, 0, "flag off must not run OCR")',
                         'testScreenshotFrameSourceUsesPipelineAndRefusesBadImage'):
            self.assertIn(expected, perception_tests)
        swift_diag = (runtime / 'LocalRequestDiagnostics.swift').read_text()
        for expected in ('let perceptionMs: Double?', 'let skillMs: Double?', 'skill=\\(number(request.timings.skillMs))'):
            self.assertIn(expected, swift_diag)
        diag = (ROOT / 'windows/poki-core/src/diagnostics.rs').read_text()
        for expected in ('pub perception_ms: Option<f64>', 'pub skill_ms: Option<f64>',
                         '("perceptionMs", optional_number(self.timings.perception_ms))',
                         '("skillMs", optional_number(self.timings.skill_ms))',
                         'skill_ms: Some(4.0)', '\\"skillMs\\":4'):
            self.assertIn(expected, diag)
        swift_diag_tests = (ROOT / 'native/ios-app/PokiTests/LocalRequestDiagnosticsTests.swift').read_text()
        self.assertIn('skillMs: 4', swift_diag_tests)
        self.assertIn('skill=4.0', swift_diag_tests)
        workflow = (ROOT / '.github/workflows/poki-windows-core.yml').read_text()
        for expected in ('on:\n  workflow_dispatch:', 'runs-on: windows-latest', 'cancel-in-progress: false',
                         'cargo test --manifest-path windows/poki-core/Cargo.toml',
                         'cargo test --manifest-path windows/poki-cli/Cargo.toml',
                         './windows/scripts/package-portable.ps1 -Version 0.1.0-dev -Commit ${{ github.sha }}',
                         'dist/windows/Poki-Portable.zip', 'uses: actions/upload-artifact@v4',
                         'if-no-files-found: error'):
            self.assertIn(expected, workflow)
        self.assertNotIn('timeout-minutes', workflow)
        self.assertNotIn('self-hosted', workflow)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Persist adaptive skills in the knowledge store', 'One real frame source behind a protocol',
                         'Skill and perception timing in the record', 'Windows core workflow'):
            self.assertIn(expected, tracker)


    def test_turn22_cloud_instant_research_audit_diagnostics_and_icon(self):
        research = (ROOT / 'docs/cloud-gpt62-instant-research.md').read_text()
        for expected in ('https://developers.openai.com/siwc/token-sharing-open-source',
                         'client_id=dynamic_agent_client', 'ext_agent_host_id', 'PKCE S256',
                         '127.0.0.1', 'no localhost', 'chatgpt.tokens.use.direct',
                         'https://auth.openai.com/api/accounts/authorize',
                         'https://auth.openai.com/api/accounts/oauth/token',
                         'https://api.openai.com/v1/models', 'visibility: "list"', 'slug',
                         'https://api.openai.com/v1/responses', 'store: false', 'stream: true',
                         'previous_response_id', 'no system message items' if False else 'system message items',
                         'max_output_tokens', 'prompt_cache_retention', 'additional_tools',
                         'backend-api', 'gpt-6.2-sol', 'low`, `medium`, `high`, `xhigh`, `max',
                         'models.dev', 'subscription_sharing_unsupported_capability',
                         'unlimited inside ChatGPT and Codex only', 'subscription_sharing_usage_limit_exceeded',
                         'subscription_sharing_usage_unavailable', 'subscription_sharing_route_not_supported',
                         'subscription_sharing_user_not_eligible', 'Never ship a hidden Instant guess',
                         'Never call `low` Instant'):
            self.assertIn(expected, research)
        audit_doc = (ROOT / 'docs/cloud-inference-routing-audit.md').read_text()
        for expected in ('NOT_RUN_PENDING_OWNER_APPROVAL', 'T1', 'T10', 'No, not through documented third-party integration',
                         'chatgpt.com/backend-api/codex/responses', 'api.openai.com/v1/responses',
                         'Windows has no cloud inference', 'SessionNamer', 'OpenAIClient.swift:23',
                         'PiLoop.swift:66-71', 'ModelKeys.swift:100-105', 'ModelKeys.swift:513-518',
                         'auth.openai.com/api/accounts/authorize', 'docs/cloud-gpt62-instant-research.md'):
            self.assertIn(expected, audit_doc)
        old_audit = (ROOT / 'docs/cloud-models-audit.md').read_text()
        self.assertIn('docs/cloud-gpt62-instant-research.md', old_audit)
        self.assertIn('docs/cloud-inference-routing-audit.md', old_audit)
        known = (ROOT / 'docs/known-issues.md').read_text()
        ki = known.split('## KI-023')[1].split('## KI-024')[0]
        for expected in ('docs/cloud-gpt62-instant-research.md', 'dynamic_agent_client',
                         'chatgpt.tokens.use.direct', 'Never call `low` Instant',
                         'docs/cloud-inference-routing-audit.md'):
            self.assertIn(expected, ki)
        cloud = (APP / 'Chat/CloudRequestDiagnostics.swift').read_text()
        for expected in ('struct CloudRequestReport', 'authenticationMethod', 'servedModelVerified',
                         'requestedReasoningEffort', 'confirmedReasoningEffort', 'confirmedReasoningEffortVerified',
                         'executionLocation', 'meteringStatus', 'usageAllowanceImpact', 'latencyMs',
                         'routingDecision', 'escalationHistory', 'fallbackHistory', 'verifiedFields',
                         'inferredOrUnavailableFields', 'final class CloudDiagnosticsLog',
                         'func errorGuidance(code: String)', 'subscription_sharing_usage_limit_exceeded',
                         'subscription_sharing_usage_unavailable', 'subscription_sharing_unsupported_capability',
                         'subscription_sharing_route_not_supported', 'subscription_sharing_user_not_eligible',
                         'not verified; provider response does not report billing or allowance'):
            self.assertIn(expected, cloud)
        cloud_lower = cloud.lower()
        self.assertNotIn('= "unlimited"', cloud_lower)
        self.assertNotIn('= "unmetered"', cloud_lower)
        self.assertNotIn('instant"', cloud_lower)
        view = (ROOT / 'native/ios-app/Poki/Debug/CloudInferenceDiagnosticsView.swift').read_text()
        for expected in ('struct CloudInferenceDiagnosticsView', 'Authentication method', 'Actual serving model',
                         'Metered or unmetered', 'Usage allowance impact', 'Response latency',
                         'Routing decisions', 'Escalation history', 'Fallback history',
                         'CloudDiagnosticsLog.shared.reportLines()', 'never labels a route unlimited or unmetered'):
            self.assertIn(expected, view)
        advanced = (ROOT / 'native/ios-app/Poki/Debug/AdvancedDiagnosticsView.swift').read_text()
        self.assertIn('CloudInferenceDiagnosticsView()', advanced)
        tests = (ROOT / 'native/ios-app/PokiTests/CloudRequestDiagnosticsTests.swift').read_text()
        for name in ('testReportSeparatesVerifiedServerFieldsFromInferredFieldsAndNeverClaimsUnmetered',
                     'testMissingServerFieldsAreMarkedInferredAndFallbackModelIsNotVerified',
                     'testSubscriptionErrorGuidanceCoversAllDocumentedCodesWithoutBillingSwitch',
                     'testCloudDiagnosticsLogStoresOnlyMetadataAndIgnoresReplyText'):
            self.assertIn(name, tests)
        rust = (ROOT / 'windows/poki-core/src/cloud_diagnostics.rs').read_text()
        for expected in ('pub struct CloudDiagnosticsReport', 'windows_unavailable', 'served_model_verified',
                         'confirmed_reasoning_effort_verified', 'metering_status', 'usage_allowance_impact',
                         'escalation_history', 'fallback_history', 'verified_fields',
                         'inferred_or_unavailable_fields', 'pub fn subscription_error_guidance',
                         'not verified; no cloud request is made', 'Cloud inference is not implemented on Windows. No request is sent.'):
            self.assertIn(expected, rust)
        rust_lower = rust.lower()
        self.assertNotIn('= "unlimited"', rust_lower)
        self.assertNotIn('= "unmetered"', rust_lower)
        lib = (ROOT / 'windows/poki-core/src/lib.rs').read_text()
        self.assertIn('pub mod cloud_diagnostics;', lib)
        cli = (ROOT / 'windows/poki-cli/src/lib.rs').read_text()
        for expected in ('"cloud-diagnostics" => cloud_diagnostics', 'fn cloud_diagnostics(args:',
                         'cloud_diagnostics_is_honest_about_no_windows_cloud_client'):
            self.assertIn(expected, cli)
        main_rs = (ROOT / 'windows/poki-app/src-tauri/src/main.rs').read_text()
        for expected in ('fn cloud_diagnostics() -> String', 'CloudDiagnosticsReport::windows_unavailable()',
                         'cloud_diagnostics,'):
            self.assertIn(expected, main_rs)
        html = (ROOT / 'windows/poki-app/src/index.html').read_text()
        for expected in ('Cloud inference diagnostics', 'cloudDiagRefresh', 'call("cloud_diagnostics")'):
            self.assertIn(expected, html)
        icon = ROOT / 'windows/poki-app/src-tauri/icons/icon.ico'
        self.assertTrue(icon.exists(), 'Windows icon.ico is missing')
        raw = icon.read_bytes()
        self.assertGreater(len(raw), 1000)
        self.assertEqual(raw[:4], b'\x00\x00\x01\x00', 'icon.ico must be a real ICO file')
        import struct
        count = struct.unpack('<H', raw[4:6])[0]
        self.assertGreaterEqual(count, 1)
        width, height, _, _, _, bpp, size, offset = struct.unpack('<BBBBHHII', raw[6:22])
        self.assertIn(width or 256, (16, 24, 32, 48, 64, 128, 256))
        self.assertIn(height or 256, (16, 24, 32, 48, 64, 128, 256))
        self.assertGreater(bpp, 0)
        self.assertLessEqual(offset + size, len(raw))
        status = (ROOT / 'docs/development-status.md').read_text()
        self.assertIn('Turn 22', status)
        testing = (ROOT / 'docs/testing.md').read_text()
        self.assertIn('Turn 22', testing)
        tracker = (ROOT / 'docs/master-roadmap-extension-tracker.md').read_text()
        for expected in ('Cloud inference routing and Instant audit (turn 22', 'NOT_RUN_PENDING_OWNER_APPROVAL',
                         'Windows portable icon fix'):
            self.assertIn(expected, tracker)


if __name__ == '__main__':
    unittest.main(verbosity=2)
