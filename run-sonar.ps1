param(
    [Parameter(Mandatory = $false)]
    [string]$SonarToken = $env:SONAR_TOKEN,
    [string]$FlutterBin = "C:\Users\pc\Desktop\Mohab\flutter_projects\flutter\bin",
    [switch]$SkipFlutterReports
)

$ErrorActionPreference = "Stop"

if (-not $SonarToken) {
    Write-Error "Provide a SonarQube token via -SonarToken <token> or the SONAR_TOKEN environment variable."
    exit 1
}

$repoRoot = $PSScriptRoot

if (-not $SkipFlutterReports) {
    $flutterBat = Join-Path $FlutterBin "flutter.bat"
    $dartBat = Join-Path $FlutterBin "dart.bat"

    if ((Test-Path $flutterBat) -and (Test-Path $dartBat)) {
        Write-Host "Generating Dart analyzer, test, and coverage reports..." -ForegroundColor Cyan
        Push-Location (Join-Path $repoRoot "sorting_factory_mobile_app")
        try {
            New-Item -ItemType Directory -Force -Path "build\reports" | Out-Null

            & $dartBat analyze --format=machine > "build\reports\analysis-results.txt" 2>&1

            $prevHttp = $env:HTTP_PROXY
            $prevHttps = $env:HTTPS_PROXY
            $prevNo = $env:NO_PROXY
            $env:HTTP_PROXY = ""
            $env:HTTPS_PROXY = ""
            $env:NO_PROXY = "127.0.0.1,localhost"
            try {
                & $flutterBat test --no-pub --machine --coverage > "build\reports\tests.output"
            } finally {
                $env:HTTP_PROXY = $prevHttp
                $env:HTTPS_PROXY = $prevHttps
                $env:NO_PROXY = $prevNo
            }

            if (Test-Path "coverage\lcov.info") {
                (Get-Content "coverage\lcov.info") | ForEach-Object {
                    if ($_.StartsWith("SF:")) { $_.Replace("\", "/") } else { $_ }
                } | Set-Content -Encoding UTF8 "coverage\lcov.info"
            }

            if (Test-Path "build\reports\tests.output") {
                $prefix = ($repoRoot.Replace("\", "/").TrimEnd("/")) + "/"
                (Get-Content "build\reports\tests.output") | ForEach-Object {
                    $_.Replace($prefix, "/usr/src/")
                } | Set-Content -Encoding UTF8 "build\reports\tests.output"
            }
        } finally {
            Pop-Location
        }
    } else {
        Write-Warning "Flutter/Dart SDK not found at '$FlutterBin'; skipping Flutter report regeneration."
    }
}

Write-Host "Running SonarScanner via Docker..." -ForegroundColor Cyan
docker run --rm `
    --network sorting_factory_project_default `
    -e SONAR_HOST_URL="http://sonarqube:9000" `
    -e SONAR_TOKEN="$SonarToken" `
    -v "${repoRoot}:/usr/src" `
    sonarsource/sonar-scanner-cli:latest `
    "-Dsonar.working.directory=/tmp/.scannerwork" `
    "-Dsonar.userHome=/tmp/.sonar"

if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

Write-Host "Done! View results at: http://localhost:9000/dashboard?id=sorting-factory-project" -ForegroundColor Green
