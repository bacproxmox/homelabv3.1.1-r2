<#
Homelab GitHub Push Launcher v2 - path prompt edition
Windows PowerShell 5.1 compatible

Double-click:
  Push-Homelab-Path-To-GitHub-v2.cmd

Flow:
  1) Ask Homelab version, e.g. 3.1.1
  2) Ask local folder path to push
  3) Normalize repo name to homelabv<version>
  4) Initialize/repair Git repository
  5) Commit changes
  6) Push to https://github.com/bacproxmox/<repo>.git

Defaults:
  GitHub owner : bacproxmox
  Git user.name: bacproxmox
  Git email    : bacproxmox@gmail.com
#>

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$GitHubOwner   = "bacproxmox"
$GitUserName   = "bacproxmox"
$GitUserEmail  = "bacproxmox@gmail.com"
$DefaultBranch = "main"
$RepoVisibility = "public"

function Write-Section {
    param([string]$Text)
    Write-Host ""
    Write-Host "============================================================"
    Write-Host (" " + $Text)
    Write-Host "============================================================"
}

function Read-Required {
    param([string]$Prompt)
    while ($true) {
        $value = Read-Host $Prompt
        if (-not [string]::IsNullOrWhiteSpace($value)) { return $value.Trim() }
        Write-Host "Bos gecilemez. Tekrar dene."
    }
}

function Normalize-HomelabRepo {
    param([string]$VersionInput)
    $v = $VersionInput.Trim()
    if ($v -match '^homelab') { return $v }
    if ($v -match '^v') { return ("homelab" + $v) }
    return ("homelabv" + $v)
}

function Clean-InputPath {
    param([string]$InputPath)
    $p = $InputPath.Trim()
    $p = $p.Trim('"')
    $p = $p.Trim("'")
    return $p
}

function Require-Command {
    param([string]$Name, [string]$Help)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "$Name bulunamadi. $Help"
    }
}

function Invoke-Git {
    param(
        [Parameter(Mandatory=$true)][string[]]$Arguments,
        [Parameter(Mandatory=$true)][string]$WorkingDirectory,
        [switch]$AllowFail,
        [switch]$Quiet
    )

    Push-Location $WorkingDirectory
    try {
        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $output = & git @Arguments 2>&1
        $code = $LASTEXITCODE
        $ErrorActionPreference = $oldEap

        $text = ($output | ForEach-Object { $_.ToString() }) -join "`n"

        if (-not $Quiet -and -not [string]::IsNullOrWhiteSpace($text)) {
            $text -split "`n" | ForEach-Object { Write-Host $_ }
        }

        if ($code -ne 0 -and -not $AllowFail) {
            if ([string]::IsNullOrWhiteSpace($text)) { $text = "ExitCode=$code" }
            throw ("git {0} basarisiz oldu:`n{1}" -f ($Arguments -join ' '), $text)
        }

        return [pscustomobject]@{ Code = $code; Output = $text }
    } finally {
        Pop-Location
    }
}

function Ensure-SafeDirectory {
    param([string]$ProjectDir)
    Write-Host "Git dubious ownership korumasi icin safe.directory ayarlaniyor..."
    $null = & git config --global --add safe.directory "*" 2>$null
    Write-Host "OK: safe.directory = *"
}

function Ensure-GitIdentityGlobal {
    Write-Host "Git global identity ayarlaniyor..."
    & git config --global user.name $GitUserName
    if ($LASTEXITCODE -ne 0) { throw "git config user.name ayarlanamadi." }

    & git config --global user.email $GitUserEmail
    if ($LASTEXITCODE -ne 0) { throw "git config user.email ayarlanamadi." }

    Write-Host ("OK: user.name  = {0}" -f $GitUserName)
    Write-Host ("OK: user.email = {0}" -f $GitUserEmail)
}

function Ensure-SafeGitignore {
    param([string]$ProjectDir)

    $gitignorePath = Join-Path $ProjectDir ".gitignore"
    $blockStart = "# >>> homelab sensitive/local ignore >>>"
    $blockEnd = "# <<< homelab sensitive/local ignore <<<"

    $block = @"
$blockStart
# Local secrets / env files
.env
*.env
!.env.example
!*env.example
secrets/
homelab-secrets/
root-homelab-secrets/

# Logs and support bundles
*.log
logs/
homelab-logs/
homelab-support-*/
homelab-support-*.tar.gz
homelab-support-*.tgz

# Backups / exports / encrypted local bundles
*.bak
*.backup
*.tar
*.tar.gz
*.tgz
*.zip
*.7z
*.rar
*.enc

# VM / disk / ISO images
*.iso
*.img
*.qcow2
*.vmdk
*.vdi
*.raw

# OS/editor noise
.DS_Store
Thumbs.db
desktop.ini
.vscode/
.idea/
$blockEnd
"@

    if (-not (Test-Path $gitignorePath)) {
        Set-Content -Path $gitignorePath -Value $block -Encoding UTF8
        Write-Host "OK: .gitignore olusturuldu."
        return
    }

    $current = Get-Content -Raw -Path $gitignorePath
    if ($current -match [regex]::Escape($blockStart)) {
        $pattern = "(?s)" + [regex]::Escape($blockStart) + ".*?" + [regex]::Escape($blockEnd)
        $updated = [regex]::Replace($current, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $block })
        Set-Content -Path $gitignorePath -Value $updated -Encoding UTF8
        Write-Host "OK: .gitignore Homelab blogu guncellendi."
    } else {
        Add-Content -Path $gitignorePath -Value ("`r`n" + $block) -Encoding UTF8
        Write-Host "OK: .gitignore Homelab blogu eklendi."
    }
}

function Remove-SensitiveFromIndex {
    param([string]$ProjectDir)

    # Keeps files on disk, removes from Git index if they were accidentally tracked.
    $pathspecs = @(
        ".env",
        "*.env",
        "secrets",
        "homelab-secrets",
        "root-homelab-secrets",
        "homelab-logs",
        "homelab-support-*",
        "*.log",
        "*.tar.gz",
        "*.tgz",
        "*.zip",
        "*.7z",
        "*.rar",
        "*.iso",
        "*.img",
        "*.qcow2",
        "*.vmdk",
        "*.vdi",
        "*.raw",
        "*.enc"
    )

    $args = @("rm", "-r", "--cached", "--ignore-unmatch", "--") + $pathspecs
    Invoke-Git -WorkingDirectory $ProjectDir -Arguments $args -AllowFail -Quiet | Out-Null
}

function Ensure-OriginRemote {
    param(
        [string]$ProjectDir,
        [string]$RemoteUrl
    )

    # IMPORTANT: Do not call `git remote get-url origin` before confirming origin exists.
    # Otherwise a fresh repo prints: error: No such remote 'origin'
    $remoteListResult = Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("remote") -Quiet
    $remoteNames = @()
    if (-not [string]::IsNullOrWhiteSpace($remoteListResult.Output)) {
        $remoteNames = $remoteListResult.Output -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }

    if ($remoteNames -contains "origin") {
        Write-Host ("origin remote guncelleniyor: {0}" -f $RemoteUrl)
        Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("remote", "set-url", "origin", $RemoteUrl) | Out-Null
    } else {
        Write-Host ("origin remote ekleniyor: {0}" -f $RemoteUrl)
        Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("remote", "add", "origin", $RemoteUrl) | Out-Null
    }
}

function Has-AnyCommit {
    param([string]$ProjectDir)
    $result = Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("rev-parse", "--verify", "HEAD") -AllowFail -Quiet
    return ($result.Code -eq 0)
}

function Get-StatusShort {
    param([string]$ProjectDir)
    $result = Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("status", "--short") -Quiet
    return $result.Output
}

function Ensure-RepoExistsOrTryCreate {
    param(
        [string]$Repo,
        [string]$RemoteUrl,
        [string]$ProjectDir
    )

    Write-Host "GitHub remote repo kontrol ediliyor..."
    $lsRemote = Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("ls-remote", $RemoteUrl) -AllowFail -Quiet
    if ($lsRemote.Code -eq 0) {
        Write-Host "OK: GitHub repo mevcut veya erisilebilir."
        return
    }

    if (Get-Command gh -ErrorAction SilentlyContinue) {
        Write-Host "Repo bulunamadi/erisilemedi. GitHub CLI ile create deneniyor..."
        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        & gh auth status *> $null
        $authCode = $LASTEXITCODE
        $ErrorActionPreference = $oldEap

        if ($authCode -eq 0) {
            $createArgs = @("repo", "create", "$GitHubOwner/$Repo", "--$RepoVisibility", "--confirm")
            $oldEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            $ghOutput = & gh @createArgs 2>&1
            $ghCode = $LASTEXITCODE
            $ErrorActionPreference = $oldEap

            if ($ghCode -eq 0) {
                Write-Host "OK: Repo GitHub CLI ile olusturuldu."
                return
            }
            Write-Host "UYARI: gh repo create tamamlanamadi. Repo zaten varsa sorun olmayabilir. Push denenecek."
            $ghOutput | ForEach-Object { Write-Host $_.ToString() }
        } else {
            Write-Host "UYARI: gh login yok gibi gorunuyor. Gerekirse once 'gh auth login' calistir."
        }
    } else {
        Write-Host "UYARI: gh bulunamadi. Repo yoksa GitHub web'de bir kere olusturman gerekir."
    }
}

function Push-WithFallback {
    param(
        [string]$ProjectDir,
        [string]$Branch
    )

    Write-Host "git push -u origin $Branch deneniyor..."
    $pushResult = Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("push", "-u", "origin", $Branch) -AllowFail
    if ($pushResult.Code -eq 0) { return }

    Write-Host "Ilk push basarisiz oldu. Remote main ile birlestirme deneniyor..."
    Write-Host "Bu genelde GitHub'da README/.gitignore olusturulduysa gerekir."

    $pullResult = Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("pull", "origin", $Branch, "--allow-unrelated-histories", "--no-rebase") -AllowFail
    if ($pullResult.Code -ne 0) {
        throw "Push basarisiz oldu ve otomatik pull/merge de tamamlanamadi. Ekrandaki conflict/hata mesajina bakmak gerekiyor."
    }

    Invoke-Git -WorkingDirectory $ProjectDir -Arguments @("push", "-u", "origin", $Branch) | Out-Null
}

try {
    Write-Section "Homelab GitHub Push Launcher v2"

    Require-Command -Name "git" -Help "Git for Windows kurulu olmali: https://git-scm.com/download/win"

    $version = Read-Required -Prompt "Homelab version no gir. Ornek: 3.1.1"
    $repo = Normalize-HomelabRepo -VersionInput $version
    $remoteUrl = "https://github.com/$GitHubOwner/$repo.git"

    Write-Host ""
    Write-Host "Push edilecek klasorun path'ini yapistir."
    Write-Host "Ornek: C:\Users\Burhan\Desktop\Homelab Project\Releases\v3.1 Releases\homelabv3.1.1-terminal-tui-stabilization\homelabv3.1.1"
    $rawPath = Read-Required -Prompt "Klasor path"
    $projectDir = Clean-InputPath -InputPath $rawPath

    if (-not (Test-Path $projectDir -PathType Container)) {
        throw "Klasor bulunamadi: $projectDir"
    }

    $projectDir = (Resolve-Path $projectDir).Path

    Write-Host ""
    Write-Host ("GitHub owner : {0}" -f $GitHubOwner)
    Write-Host ("Repo         : {0}" -f $repo)
    Write-Host ("Remote URL   : {0}" -f $remoteUrl)
    Write-Host ("Local path   : {0}" -f $projectDir)

    Write-Section "Git ayarlari"
    Ensure-SafeDirectory -ProjectDir $projectDir
    Ensure-GitIdentityGlobal

    Write-Section "Local Git repo hazirlaniyor"
    if (-not (Test-Path (Join-Path $projectDir ".git") -PathType Container)) {
        Write-Host "git init calistiriliyor..."
        Invoke-Git -WorkingDirectory $projectDir -Arguments @("init") | Out-Null
    } else {
        Write-Host "OK: .git klasoru mevcut."
    }

    Invoke-Git -WorkingDirectory $projectDir -Arguments @("config", "init.defaultBranch", $DefaultBranch) -AllowFail -Quiet | Out-Null
    Invoke-Git -WorkingDirectory $projectDir -Arguments @("symbolic-ref", "HEAD", "refs/heads/$DefaultBranch") -AllowFail -Quiet | Out-Null

    Ensure-SafeGitignore -ProjectDir $projectDir

    Write-Section "Commit hazirlaniyor"
    Invoke-Git -WorkingDirectory $projectDir -Arguments @("add", "--all") | Out-Null
    Remove-SensitiveFromIndex -ProjectDir $projectDir

    $status = Get-StatusShort -ProjectDir $projectDir
    if ([string]::IsNullOrWhiteSpace($status)) {
        Write-Host "Commit edilecek degisiklik yok. Mevcut commit push edilecek."
    } else {
        Write-Host "Git status:"
        $status -split "`n" | ForEach-Object { if (-not [string]::IsNullOrWhiteSpace($_)) { Write-Host $_ } }
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $commitMessage = "Update $repo - $timestamp"
        Invoke-Git -WorkingDirectory $projectDir -Arguments @("commit", "-m", $commitMessage) | Out-Null
        Write-Host ("OK: Commit olustu: {0}" -f $commitMessage)
    }

    if (Has-AnyCommit -ProjectDir $projectDir) {
        Invoke-Git -WorkingDirectory $projectDir -Arguments @("branch", "-M", $DefaultBranch) -AllowFail | Out-Null
    } else {
        Write-Host "Commit yok. Klasor bos olabilir; push atlanacak."
    }

    Write-Section "Remote hazirlaniyor"
    Ensure-OriginRemote -ProjectDir $projectDir -RemoteUrl $remoteUrl

    Write-Section "GitHub repo / push"
    Ensure-RepoExistsOrTryCreate -Repo $repo -RemoteUrl $remoteUrl -ProjectDir $projectDir

    if (Has-AnyCommit -ProjectDir $projectDir) {
        Push-WithFallback -ProjectDir $projectDir -Branch $DefaultBranch
        Write-Host ""
        Write-Host "OK: Push tamamlandi."
        Write-Host ("GitHub: https://github.com/{0}/{1}" -f $GitHubOwner, $repo)
    }

    Write-Section "Tamamlandi"
    Write-Host "Bitti. GitHub sayfasini refresh ederek kontrol edebilirsin."

} catch {
    Write-Host ""
    Write-Host ("HATA: {0}" -f $_.Exception.Message)
    Write-Host ""
    Write-Host "Kontrol listesi:"
    Write-Host "- Git for Windows kurulu mu?"
    Write-Host "- GitHub CLI login gerekiyorsa: gh auth login"
    Write-Host "- Repo yoksa GitHub'da bacproxmox/<repo> olarak olusturuldu mu?"
    Write-Host "- Path dogru klasoru gosteriyor mu?"
    Write-Host ""
    Read-Host "Cikmak icin Enter"
    exit 1
}

Read-Host "Cikmak icin Enter"
