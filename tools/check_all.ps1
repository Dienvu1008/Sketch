# Runs every automated check for the S2 packages and prints one summary line per step.
#   powershell -File tools/check_all.ps1
# Benchmarks are separate (see docs/sketch/S2-implementation-report.md); this script runs analyzers, tests and the purity check.
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$failed = 0

function Step($name, $dir, [scriptblock]$cmd) {
  Push-Location (Join-Path $root $dir)
  try {
    $out = & $cmd 2>&1 | Out-String
    $last = ($out.Trim() -split "`n" | Select-Object -Last 1).Trim()
    $ok = $LASTEXITCODE -eq 0
    if (-not $ok) { $script:failed++ }
    "{0,-34} {1}  {2}" -f $name, $(if ($ok) { 'OK  ' } else { 'FAIL' }), $last
  } finally { Pop-Location }
}

Step 'engine purity'            '.'                         { dart run tools/check_engine_purity.dart }
Step 'package boundaries'       '.'                         { dart run tools/check_boundaries.dart }
Step 'licenses'                 '.'                         { dart run tools/check_licenses.dart }
Step 'sketch_engine analyze'    'packages/sketch_engine'    { dart pub get | Out-Null; dart analyze }  # pub get: a fresh checkout has no package config yet
Step 'sketch_engine test'       'packages/sketch_engine'    { dart test }
Step 'sketch_flutter analyze'   'packages/sketch_flutter'   { flutter analyze }
Step 'sketch_flutter test'      'packages/sketch_flutter'   { flutter test }
Step 'example analyze'          'example'                   { flutter analyze }
Step 'example test'             'example'                   { flutter test }
Step 'spike s1 test (historical)' 'spikes/s1'               { flutter test }
Step 'spike banded_cache analyze' 'spikes/banded_cache'   { flutter analyze }
Step 'spike banded_cache test'    'spikes/banded_cache'   { flutter test }

if ($failed -gt 0) { "$failed step(s) failed"; exit 1 } else { 'all steps passed' }
