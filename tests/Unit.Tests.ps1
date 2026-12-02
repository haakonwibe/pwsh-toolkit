#Requires -Version 7.0

# pwsh-toolkit UNIT tests.
#
# Complements Smoke.Tests.ps1, which verifies the profile *loads* and every
# command *exists*. These tests verify what those can't: the actual BEHAVIOR of
# the pure-logic functions. Every bug fixed in 0.1.25/0.1.26 (touch truncating
# files, `la` showing nothing, `which` returning blank for aliases, `which`
# hanging on circular aliases / erroring on bad wildcards) loaded fine and the
# commands all existed — they were behavioral bugs the smoke suite is blind to.
# Each of those failure modes now has a guard here.
#
# Strategy: dot-source individual Common/*.ps1 files in-process with a minimal
# mocked $script:Config (cheaper and more direct than the smoke suite's child
# processes — these functions don't need a real loaded profile). The files have
# no problematic load-time side effects given a Config whose ToolkitRoot points
# nowhere real (so Aliases.ps1's optional DownloadsOrganizer dot-source is
# skipped) and a preset NotesRoot (so Notes.ps1 skips its resolution cascade).

BeforeAll {
    $repoRoot  = Split-Path $PSScriptRoot -Parent
    $commonDir = Join-Path $repoRoot 'Profiles/Common'

    # Minimal Config so files with load-time references resolve cleanly without
    # triggering side effects (no DownloadsOrganizer load, no notes I/O).
    $script:Config = @{
        ToolkitRoot   = Join-Path ([IO.Path]::GetTempPath()) 'pwsh-toolkit-unit-nonexistent'
        NotesRoot     = Join-Path ([IO.Path]::GetTempPath()) 'pwsh-toolkit-unit-notes'
        RemoteServers = @()
        ProjectRoots  = @()
    }

    . (Join-Path $commonDir 'AppData.ps1')        # Get-ToolkitDataPath — must precede the files that bind store paths at load
    . (Join-Path $commonDir 'Aliases.ps1')        # touch, which, ll, la, ask
    . (Join-Path $commonDir 'Navigation.ps1')     # mkcd, up
    . (Join-Path $commonDir 'Recent.ps1')         # Get-RecentFile, Format-FileAge (needs Navigation's $script:OneDrivePath)
    . (Join-Path $commonDir 'Clipboard.ps1')      # cb, psnip + snippet helpers (age via Recent's Format-FileAge, psnip's hint via How's Out-HowCommand)
    . (Join-Path $commonDir 'Peek.ps1')           # Get-PeekTool + exe finders
    . (Join-Path $commonDir 'RemoteServers.ps1')  # Format-RemoteServerDisplay, Get-RemoteServerByMatch
    . (Join-Path $commonDir 'Picker.ps1')         # Get-PickerScrollTop
    . (Join-Path $commonDir 'Notes.ps1')          # note, notes, Get-NoteSummary (NotesRoot preset above, so no cascade)
    . (Join-Path $commonDir 'PwshUpdate.ps1')     # pwshup, Get-PwshUpdateWarning, Get-PwshupInvocation
    . (Join-Path $commonDir 'Projects.ps1')       # Find-GitProject, Get-ProjectRoot
    . (Join-Path $commonDir 'SystemUtilities.ps1') # Test-NativeSudoEnabled
    . (Join-Path $commonDir 'PoshThemes.ps1')      # Get-PoshThemePool
    . (Join-Path $commonDir 'Terminal.ps1')        # Update-FontFaceText
    . (Join-Path $commonDir 'Catalog.ps1')         # Get-ToolkitCommand
    . (Join-Path $commonDir 'Json.ps1')            # Show-Json + Format-JsonColor
    . (Join-Path $commonDir 'ScheduledTasks.ps1')  # Format-TaskResult, Test-ToolkitTaskVisible
    . (Join-Path $commonDir 'SecretManagement.ps1')  # Get-OrCreateSecret, Get-StoredSecrets, Remove-StoredSecret (vault cmdlets mocked below)
    . (Join-Path $commonDir 'How.ps1')          # how, Get-HowCandidate, Out-HowCommand
    . (Join-Path $commonDir 'InstalledApps.ps1')   # Test-ArpEntryVisible, Split-UninstallCommand, Resolve-UninstallCommand
    . (Join-Path $repoRoot 'Profiles/M365/IntuneManagement.ps1')  # Get-ComplianceBucket, ConvertTo-IntuneDashboardHtml (defining these needs no Graph)
    . (Join-Path $repoRoot 'Profiles/M365/IntuneWin32Apps.ps1')   # Get-IntuneWin32App, Get-IntuneWin32AppContentInfo (mocked below)
    . (Join-Path $repoRoot 'Profiles/M365/IntuneAssignments.ps1') # Get-IntuneAssignment (mocked below)
}

Describe 'touch' {

    BeforeEach {
        # Fresh isolated working directory per test so relative paths are clean.
        $script:tdir = Join-Path ([IO.Path]::GetTempPath()) ("touch-ut-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tdir | Out-Null
        Push-Location $tdir
    }
    AfterEach {
        Pop-Location
        Remove-Item -LiteralPath $tdir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'creates a new empty file when absent' {
        touch 'new.txt'
        'new.txt'           | Should -Exist
        (Get-Item 'new.txt').Length | Should -Be 0
    }

    It 'does NOT truncate an existing file (the 0.1.25 data-loss bug)' {
        Set-Content -LiteralPath 'keep.txt' -Value 'IMPORTANT CONTENT' -NoNewline
        touch 'keep.txt'
        Get-Content -Raw -LiteralPath 'keep.txt' | Should -Be 'IMPORTANT CONTENT'
    }

    It 'bumps the last-write time of an existing file' {
        Set-Content -LiteralPath 'stamp.txt' -Value 'x'
        $old = (Get-Date).AddDays(-2)
        (Get-Item 'stamp.txt').LastWriteTime = $old
        touch 'stamp.txt'
        (Get-Item 'stamp.txt').LastWriteTime | Should -BeGreaterThan $old
    }

    It 'creates missing parent directories for a nested path' {
        touch 'sub\deeper\file.txt'
        'sub\deeper\file.txt' | Should -Exist
    }

    It 'accepts multiple targets in one call' {
        touch 'a.txt' 'b.txt' 'c.txt'
        'a.txt' | Should -Exist
        'b.txt' | Should -Exist
        'c.txt' | Should -Exist
    }

    It 'works with an absolute path' {
        $abs = Join-Path $tdir 'abs.txt'
        touch $abs
        $abs | Should -Exist
    }
}

Describe 'lh' {

    BeforeEach {
        $script:ldir = Join-Path ([IO.Path]::GetTempPath()) ("lh-ut-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $ldir | Out-Null
        Set-Content -LiteralPath (Join-Path $ldir 'visible.txt') -Value 'x'
        (New-Item -ItemType File -Path (Join-Path $ldir 'secret.txt')).Attributes = 'Hidden'
        (New-Item -ItemType File -Path (Join-Path $ldir 'sysfile.txt')).Attributes = 'System'
        Push-Location $ldir
    }
    AfterEach {
        Pop-Location
        Remove-Item -LiteralPath $ldir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'shows hidden and system entries and hides normal ones' {
        $out = lh | Out-String
        $out | Should -Match 'secret.txt'    # hidden
        $out | Should -Match 'sysfile.txt'   # system
        $out | Should -Not -Match 'visible.txt'
    }
}

Describe 'which' {

    It 'returns the on-disk path for an application' {
        # pwsh is guaranteed present (we are running under it).
        which pwsh | Should -Match 'pwsh(\.exe)?$'
    }

    It 'resolves an alias to the command it ultimately runs' {
        Set-Alias _ut_alias Get-ChildItem -Scope Global -Force
        try   { which _ut_alias | Should -Match 'Get-ChildItem' }
        finally { Remove-Item Alias:_ut_alias -Force -ErrorAction SilentlyContinue }
    }

    It 'labels a cmdlet with its module' {
        which Get-ChildItem | Should -Match '\[cmdlet in'
    }

    It 'labels a function' {
        function _ut_fn { }
        which _ut_fn | Should -Match '\[function\]'
    }

    It 'prints a not-found message and returns nothing for an unknown command' {
        # Write-Host goes to the information stream (6); suppress it so we can
        # assert on the (empty) return value.
        $result = which _ut_definitely_not_a_command_zzz 6>$null
        $result | Should -BeNullOrEmpty
    }

    It 'does NOT hang on a circular alias (the 0.1.26 infinite-loop bug)' {
        Set-Alias _ut_circA _ut_circB -Scope Global -Force
        Set-Alias _ut_circB _ut_circA -Scope Global -Force
        try {
            # The 20-hop cap guarantees termination; assert the sentinel.
            which _ut_circA | Should -Match '\(circular\)'
        }
        finally {
            Remove-Item Alias:_ut_circA, Alias:_ut_circB -Force -ErrorAction SilentlyContinue
        }
    }

    It 'does NOT throw on an invalid wildcard pattern (the 0.1.26 red-error bug)' {
        # `no[such` is an unbalanced bracket — Get-Command throws during pattern
        # compilation, which -ErrorAction Ignore does not suppress.
        { which 'no[such' 6>$null } | Should -Not -Throw
    }

    It 'still globs a valid wildcard to a single match' {
        which 'Get-Childit*' | Should -Match 'Get-ChildItem'
    }
}

Describe 'Get-PeekTool (archive tool dispatch)' {

    Context 'WinRAR and 7-Zip both present' {
        BeforeEach {
            Mock Get-PeekRarExe { 'C:\WinRAR\Rar.exe' }
            Mock Get-Peek7zExe  { 'C:\7-Zip\7z.exe' }
        }
        It '.rar uses WinRAR' { (Get-PeekTool '.rar').Kind | Should -Be 'rar' }
        It '.zip uses 7-Zip'  { (Get-PeekTool '.zip').Kind | Should -Be '7z' }
        It 'is case-insensitive on the extension' { (Get-PeekTool '.RAR').Kind | Should -Be 'rar' }
    }

    Context 'only 7-Zip present' {
        BeforeEach {
            Mock Get-PeekRarExe { $null }
            Mock Get-Peek7zExe  { 'C:\7-Zip\7z.exe' }
        }
        It '.rar falls back to 7-Zip' { (Get-PeekTool '.rar').Kind | Should -Be '7z' }
        It '.7z uses 7-Zip'          { (Get-PeekTool '.7z').Kind  | Should -Be '7z' }
    }

    Context 'neither tool present' {
        BeforeEach {
            Mock Get-PeekRarExe { $null }
            Mock Get-Peek7zExe  { $null }
        }
        It '.zip falls back to the built-in extractor' { (Get-PeekTool '.zip').Kind | Should -Be 'builtin-zip' }
        It '.rar has no available tool' { Get-PeekTool '.rar' | Should -BeNullOrEmpty }
        It '.7z has no available tool'  { Get-PeekTool '.7z'  | Should -BeNullOrEmpty }
    }
}

Describe 'winup -Elevated' {

    It 'relaunches the winget script elevated, forwarding args, with -Elevated stripped' {
        Mock Get-SudoExe { $null }   # force the new-elevated-window fallback (no real sudo)
        Mock Start-Process { }       # don't actually launch anything
        Invoke-WingetUpgradeMenu -Elevated -All
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $Verb -eq 'RunAs' -and
            $ArgumentList -contains '-NoExit' -and
            $ArgumentList -contains '-NoProfile' -and
            $ArgumentList -contains '-File' -and
            $ArgumentList -contains '-All' -and          # extra arg forwarded to the script
            $ArgumentList -notcontains '-Elevated'        # the switch itself is consumed, not forwarded
        }
    }
}

Describe 'sudo' {

    BeforeEach {
        Mock Get-SudoExe { $null }   # force the new-elevated-window fallback
        Mock Start-Process { }       # never actually elevate
    }

    It 'runs a script block through an elevated pwsh' {
        # Windows has no per-cmdlet elevation, so the block's text is handed to
        # a new elevated process. This is the form to use for anything with
        # switches of its own - see the binding tests below for why.
        sudo { Get-ChildItem 'C:\Logs' | Remove-Item -Verbose }
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $Verb -eq 'RunAs' -and
            $ArgumentList -contains '-NoProfile' -and
            $ArgumentList -contains '-Command' -and
            @($ArgumentList | Where-Object { $_ -match 'Get-ChildItem' -and $_ -match 'Remove-Item -Verbose' }).Count -eq 1
        }
    }

    It 'still forwards a bare command with its arguments' {
        # Regression: a [scriptblock] parameter at position 0 is tried first for
        # ANY positional argument, so a parameter-set implementation broke this
        # with "cannot convert winget to ScriptBlock". The dispatch is on the
        # runtime type of the first remaining argument instead.
        sudo winget upgrade --all
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            @($ArgumentList | Where-Object { $_ -match 'winget upgrade --all' }).Count -eq 1
        }
    }

    It 'keeps an argument containing spaces in one piece' {
        sudo Remove-Item 'C:\Program Files\x.txt' -Force
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            @($ArgumentList | Where-Object { $_ -match "'C:\\Program Files\\x\.txt'" }).Count -eq 1
        }
    }

    It 'opens a bare elevated shell when given nothing' {
        sudo
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $Verb -eq 'RunAs' }
    }

    It 'delegates to a real sudo instead of opening a new window' {
        # A harmless stand-in for sudo.exe. Pointing this at the real one made
        # the suite sit on a UAC prompt for two minutes - the call operator
        # actually runs it, and Pester cannot intercept that.
        $script:fakeSudo = Join-Path $TestDrive 'fake-sudo.cmd'
        Set-Content -LiteralPath $script:fakeSudo -Value '@echo off' -Encoding ascii
        Mock Get-SudoExe { $script:fakeSudo }
        Mock Start-Process { }
        sudo { Get-Date }
        Should -Invoke Start-Process -Times 0 -Exactly
    }
}

Describe 'Get-ToolkitCommand' {

    BeforeAll {
        $script:savedRoot = $script:ProfileRoot
        $script:ProfileRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'Profiles'
    }
    AfterAll { $script:ProfileRoot = $script:savedRoot }

    It 'discovers the public commands with synopses' {
        $cmds = @(Get-ToolkitCommand)
        $cmds.Count            | Should -BeGreaterThan 30
        $cmds.Command          | Should -Contain 'prj'
        $cmds.Command          | Should -Contain 'toolkit'
        # display name uses the alias for wrapper functions
        $cmds.Command          | Should -Contain 'winup'
    }

    It 'hides internal helpers by default but -All reveals them' {
        @(Get-ToolkitCommand).Command       | Should -Not -Contain 'Show-Picker'
        @(Get-ToolkitCommand -All).Function | Should -Contain 'Show-Picker'
    }

    It 'excludes script-scoped (private) functions' {
        @(Get-ToolkitCommand).Function | Should -Not -Contain 'script:Wrap-Text'
    }
}

Describe 'Update-FontFaceText (Windows Terminal font edit)' {

    It 'replaces the face value and preserves the rest of the JSON' {
        $json = '{ "profiles": { "list": [ { "name": "PowerShell", "font": { "face": "Old Font" }, "guid": "{abc}" } ] } }'
        $out  = Update-FontFaceText -Json $json -Font 'MesloLGM Nerd Font'
        $out | Should -Match '"face"\s*:\s*"MesloLGM Nerd Font"'
        $out | Should -Not -Match 'Old Font'
        $out | Should -Match '"guid": "\{abc\}"'          # untouched
        $out | Should -Match '"name": "PowerShell"'       # untouched
    }

    It 'produces valid JSON' {
        $json = '{ "profiles": { "defaults": { "font": { "face": "Consolas" } } } }'
        $out  = Update-FontFaceText -Json $json -Font 'Cascadia Code'
        { $out | ConvertFrom-Json } | Should -Not -Throw
        ($out | ConvertFrom-Json).profiles.defaults.font.face | Should -Be 'Cascadia Code'
    }

    It 'only changes the first face when several exist' {
        $json = '{ "a": { "face": "One" }, "b": { "face": "Two" } }'
        $out  = Update-FontFaceText -Json $json -Font 'X'
        ($out | ConvertFrom-Json).a.face | Should -Be 'X'
        ($out | ConvertFrom-Json).b.face | Should -Be 'Two'
    }
}

Describe 'Get-PoshThemePool' {

    BeforeAll {
        $script:savedCache = $script:PoshThemeCache
        $script:savedRoot  = $script:ProfileRoot
        $script:tCache = Join-Path ([IO.Path]::GetTempPath()) ("posh-cache-" + [Guid]::NewGuid().ToString('N'))
        $script:tRoot  = Join-Path ([IO.Path]::GetTempPath()) ("posh-root-"  + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tCache | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $tRoot 'OhMyPosh') -Force | Out-Null
        # Gallery cache: atomic + shared. Bundled: default + shared (a duplicate name).
        'x' | Set-Content (Join-Path $tCache 'atomic.omp.json')
        'x' | Set-Content (Join-Path $tCache 'shared.omp.json')
        'x' | Set-Content (Join-Path $tRoot 'OhMyPosh\default.omp.json')
        'x' | Set-Content (Join-Path $tRoot 'OhMyPosh\shared.omp.json')
        $script:PoshThemeCache = $tCache
        $script:ProfileRoot    = $tRoot
    }
    AfterAll {
        $script:PoshThemeCache = $script:savedCache
        $script:ProfileRoot    = $script:savedRoot
        Remove-Item -LiteralPath $tCache -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tRoot  -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'merges the gallery cache and bundled themes' {
        $names = @(Get-PoshThemePool).Name
        $names | Should -Contain 'atomic.omp.json'    # from cache
        $names | Should -Contain 'default.omp.json'   # from bundled
    }

    It 'de-duplicates by file name' {
        $names = @(Get-PoshThemePool).Name
        @($names | Where-Object { $_ -eq 'shared.omp.json' }).Count | Should -Be 1
    }
}

Describe 'Format-ByteSize' {

    It 'selects the right unit and renders MB/KB as whole numbers' {
        Format-ByteSize 0     | Should -Be '0 KB'
        Format-ByteSize 512KB | Should -Be '512 KB'
        Format-ByteSize 250MB | Should -Be '250 MB'
        Format-ByteSize 16MB  | Should -Be '16 MB'
    }

    It 'gives TB and GB one decimal by default (separator is culture-dependent)' {
        Format-ByteSize 4GB | Should -Match '^4[.,]0 GB$'
        Format-ByteSize 2TB | Should -Match '^2[.,]0 TB$'
    }

    It 'honors -DecimalUnits — the df style renders whole GB' {
        Format-ByteSize 256GB -DecimalUnits 'TB' | Should -Be '256 GB'
    }

    It 'right-aligns the number to -Width' {
        Format-ByteSize 256GB -DecimalUnits 'TB' -Width 5 | Should -Be '  256 GB'
    }
}

Describe 'Test-NerdFontInstalled' {

    It 'is true when a Nerd Font is registered' {
        Mock Get-ItemProperty { [pscustomobject]@{ 'MesloLGM Nerd Font Regular (TrueType)' = 'meslo.ttf' } }
        Test-NerdFontInstalled | Should -BeTrue
    }

    It 'is true for a Powerline-patched or abbreviated NF name' {
        Mock Get-ItemProperty { [pscustomobject]@{ 'CaskaydiaCove NF (TrueType)' = 'caskaydia.ttf' } }
        Test-NerdFontInstalled | Should -BeTrue
    }

    It 'is false when only ordinary fonts are present' {
        Mock Get-ItemProperty { [pscustomobject]@{ 'Arial (TrueType)' = 'arial.ttf'; 'Consolas (TrueType)' = 'consola.ttf' } }
        Test-NerdFontInstalled | Should -BeFalse
    }
}

Describe 'Test-NativeSudoEnabled' {

    It 'is true when the Sudo Enabled value is a non-zero mode' {
        Mock Get-ItemProperty { [pscustomobject]@{ Enabled = 3 } }
        Test-NativeSudoEnabled | Should -BeTrue
    }

    It 'is false when Enabled is 0 (disabled)' {
        Mock Get-ItemProperty { [pscustomobject]@{ Enabled = 0 } }
        Test-NativeSudoEnabled | Should -BeFalse
    }

    It 'is false when the key or value is absent' {
        Mock Get-ItemProperty { $null }
        Test-NativeSudoEnabled | Should -BeFalse
    }
}

Describe 'peek -Clean' {

    It 'deletes the peek tree even when run from inside it (8.3-path safe)' {
        # Regression guard: $env:TEMP is the 8.3 short form but Get-Location is
        # the long form, so the old `-like "$PeekRoot*"` inside-check missed and
        # Remove-Item failed on the cwd ("in use"). Point PeekRoot at an isolated
        # temp dir so we never touch a real peek, jump inside, then -Clean.
        $startLoc  = (Get-Location).Path
        $savedRoot = $script:PeekRoot
        try {
            $script:PeekRoot = Join-Path ([IO.Path]::GetTempPath()) ("peek-ut-" + [Guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path (Join-Path $script:PeekRoot 'inner') -Force | Out-Null
            Invoke-JumpTo -Path (Join-Path $script:PeekRoot 'inner')   # cd in (long form), pushes jb history

            peek -Clean 6>$null   # 6>$null swallows the Write-Host status stream

            Test-Path -LiteralPath $script:PeekRoot | Should -BeFalse   # tree gone, no "in use"
        }
        finally {
            Set-Location -LiteralPath $startLoc
            if (Test-Path -LiteralPath $script:PeekRoot) {
                Remove-Item -LiteralPath $script:PeekRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
            $script:PeekRoot = $savedRoot
        }
    }
}

Describe 'Show-Json' {

    It 'reflows minified JSON to indented form' {
        $out = '{"a":1,"b":[2,3]}' | Show-Json -NoColor | Out-String
        $out | Should -Match '(?m)^\s+"a": 1'   # key indented onto its own line
        $out | Should -Match '(?m)^\s+2,?\s*$'   # array element on its own line
    }

    It 'serializes piped objects to JSON' {
        $out = [pscustomobject]@{ x = 5; y = 'hi' } | Show-Json -NoColor | Out-String
        ($out | ConvertFrom-Json).x | Should -Be 5
        ($out | ConvertFrom-Json).y | Should -Be 'hi'
    }

    It 'drops comments when reflowing without -Raw, but keeps the data' {
        $src = "{`n  // a note`n  `"n`": 1`n}"
        $out = $src | Show-Json -NoColor | Out-String
        $out | Should -Not -Match 'a note'
        ($out | ConvertFrom-Json).n | Should -Be 1
    }

    It 'preserves comments and layout verbatim with -Raw' {
        $src = "{`n  // a note`n  `"n`": 1`n}"
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ("sj-" + [Guid]::NewGuid().ToString('N') + '.jsonc')
        Set-Content -LiteralPath $tmp -Value $src -Encoding utf8
        try {
            $out = Show-Json -Path $tmp -Raw -NoColor | Out-String
            $out | Should -Match 'a note'
        } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }

    It 'does not throw on input that is not JSON — shows it as-is (the no-data-loss guard)' {
        { '{ not valid json' | Show-Json -NoColor 3>$null } | Should -Not -Throw
        ('{ not valid json' | Show-Json -NoColor 3>$null) | Out-String | Should -Match 'not valid json'
    }

    It 'errors on a missing file path' {
        { Show-Json -Path (Join-Path ([IO.Path]::GetTempPath()) 'no-such-file-xyz.json') -ErrorAction Stop } |
            Should -Throw
    }
}

Describe 'Format-JsonColor (token highlighting)' {

    It 'wraps each token kind in its own ANSI color code' {
        $esc = [char]27
        $colored = Format-JsonColor '{"k":"v","n":1,"b":true,"z":null}'
        $colored | Should -Match ([regex]::Escape("$esc[96m"))   # key      -> cyan
        $colored | Should -Match ([regex]::Escape("$esc[92m"))   # string   -> green
        $colored | Should -Match ([regex]::Escape("$esc[93m"))   # number   -> yellow
        $colored | Should -Match ([regex]::Escape("$esc[95m"))   # literal  -> magenta
        $colored | Should -Match ([regex]::Escape("$esc[90m"))   # punct    -> gray
    }

    It 'colors a property name (key) differently from a string value' {
        $esc = [char]27
        # "k" is a key (cyan 96); "v" is a value (green 92)
        $colored = Format-JsonColor '{"k":"v"}'
        $colored | Should -Match ([regex]::Escape("$esc[96m`"k`"$esc[0m"))
        $colored | Should -Match ([regex]::Escape("$esc[92m`"v`"$esc[0m"))
    }

    It 'does NOT treat a // inside a quoted string as a comment' {
        $esc     = [char]27
        $slashes = [char]47 + [char]47
        $colored = Format-JsonColor ('{"u":"a' + $slashes + 'b"}')
        # the whole "a//b" must be one green string, not split by a gray comment
        $colored | Should -Match ([regex]::Escape("$esc[92m`"a${slashes}b`"$esc[0m"))
    }
}

Describe 'Format-RemoteServerDisplay' {

    It 'formats a configured entry as "Label (Address)"' {
        $s = [pscustomobject]@{ Label = 'Lab DC'; Address = 'dc01.lab.local' }
        Format-RemoteServerDisplay $s | Should -Be 'Lab DC (dc01.lab.local)'
    }

    It 'formats an ad-hoc entry (Label == Address) as just the address' {
        $s = [pscustomobject]@{ Label = '10.0.0.2'; Address = '10.0.0.2' }
        Format-RemoteServerDisplay $s | Should -Be '10.0.0.2'
    }
}

Describe 'Get-RemoteServerByMatch' {

    BeforeEach {
        $script:Config.RemoteServers = @(
            [pscustomobject]@{ Label = 'Lab DC'; Address = 'dc01.lab.local'; User = 'lab\admin' }
            [pscustomobject]@{ Label = 'Build';  Address = 'build.contoso.com' }
        )
    }
    AfterEach { $script:Config.RemoteServers = @() }

    It 'matches on a label substring (case-insensitive)' {
        (Get-RemoteServerByMatch -Match 'build').Address | Should -Be 'build.contoso.com'
    }

    It 'matches on an address substring' {
        (Get-RemoteServerByMatch -Match 'lab.local').Label | Should -Be 'Lab DC'
    }

    It 'returns nothing when no entry matches' {
        Get-RemoteServerByMatch -Match 'nope-no-such-host' | Should -BeNullOrEmpty
    }

    It 'returns nothing for an empty match' {
        Get-RemoteServerByMatch -Match '' | Should -BeNullOrEmpty
    }
}

Describe 'mkcd' {

    BeforeEach {
        $script:base = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ("mkcd-ut-" + [Guid]::NewGuid().ToString('N')))).FullName
        Push-Location $base
    }
    AfterEach {
        Pop-Location
        Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'creates a nested directory (with parents) and changes into it' {
        mkcd 'a\b\c'
        (Get-Location).Path | Should -Be (Get-Item (Join-Path $base 'a\b\c')).FullName
    }
}

Describe 'up' {

    BeforeEach {
        $script:base = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ("up-ut-" + [Guid]::NewGuid().ToString('N')))).FullName
        New-Item -ItemType Directory -Path (Join-Path $base 'x\y\z') | Out-Null
        Push-Location (Join-Path $base 'x\y\z')
    }
    AfterEach {
        Pop-Location
        Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'goes up one level by default' {
        up
        (Get-Location).Path | Should -Be (Get-Item (Join-Path $base 'x\y')).FullName
    }

    It 'goes up N levels' {
        up 2
        (Get-Location).Path | Should -Be (Get-Item (Join-Path $base 'x')).FullName
    }
}

Describe 'recent (Get-RecentFile)' {

    BeforeEach {
        # Two source folders with files at staggered ages, plus noise a correct
        # implementation must skip: a subdirectory and a nonexistent folder.
        $script:rdir1 = Join-Path ([IO.Path]::GetTempPath()) ("rf-ut1-" + [Guid]::NewGuid().ToString('N'))
        $script:rdir2 = Join-Path ([IO.Path]::GetTempPath()) ("rf-ut2-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $rdir1, $rdir2 | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $rdir1 'subdir') | Out-Null
        Set-Content -LiteralPath (Join-Path $rdir1 'old.txt')    -Value 'x'
        Set-Content -LiteralPath (Join-Path $rdir1 'newest.txt') -Value 'x'
        Set-Content -LiteralPath (Join-Path $rdir2 'middle.txt') -Value 'x'
        (Get-Item (Join-Path $rdir1 'old.txt')).LastWriteTime    = (Get-Date).AddDays(-3)
        (Get-Item (Join-Path $rdir2 'middle.txt')).LastWriteTime = (Get-Date).AddHours(-2)
    }
    AfterEach {
        Remove-Item -LiteralPath $rdir1, $rdir2 -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'returns files newest-first across folders' {
        (Get-RecentFile -Folder $rdir1, $rdir2).Name | Should -Be @('newest.txt', 'middle.txt', 'old.txt')
    }

    It 'honors -Limit' {
        @(Get-RecentFile -Folder $rdir1, $rdir2 -Limit 2).Count | Should -Be 2
    }

    It 'skips nonexistent folders without error' {
        $ghost = Join-Path ([IO.Path]::GetTempPath()) 'rf-ut-no-such-dir'
        { Get-RecentFile -Folder $rdir1, $ghost } | Should -Not -Throw
        @(Get-RecentFile -Folder $rdir1, $ghost).Count | Should -Be 2
    }

    It 'lists files only, not directories' {
        (Get-RecentFile -Folder $rdir1).Name | Should -Not -Contain 'subdir'
    }

    It 'defaults to $script:RecentFolders' {
        $saved = $script:RecentFolders
        try {
            $script:RecentFolders = @($rdir2)
            (Get-RecentFile).Name | Should -Be @('middle.txt')
        } finally { $script:RecentFolders = $saved }
    }
}

Describe 'Format-FileAge' {

    It 'says now for fresh (and future) timestamps' {
        Format-FileAge (Get-Date)              | Should -Be 'now'
        Format-FileAge (Get-Date).AddHours(1)  | Should -Be 'now'
    }

    It 'uses minutes under an hour' {
        Format-FileAge (Get-Date).AddMinutes(-5) | Should -Be '5m'
    }

    It 'uses hours under a day' {
        Format-FileAge (Get-Date).AddHours(-3) | Should -Be '3h'
    }

    It 'uses days under 30' {
        Format-FileAge (Get-Date).AddDays(-12) | Should -Be '12d'
    }

    It 'falls back to a date at 30+ days' {
        $t = (Get-Date).AddDays(-45)
        Format-FileAge $t | Should -Be $t.ToString('yyyy-MM-dd')
    }
}

Describe 'Daily notes (note / notes)' {

    BeforeEach {
        $script:savedNotesRoot = $script:Config.NotesRoot
        $script:nroot = Join-Path ([IO.Path]::GetTempPath()) ("notes-ut-" + [Guid]::NewGuid().ToString('N'))
        $script:Config.NotesRoot = $nroot
        $script:todayFile = Join-Path $nroot "$(Get-Date -Format 'yyyy-MM-dd').md"
    }
    AfterEach {
        $script:Config.NotesRoot = $savedNotesRoot
        Remove-Item -LiteralPath $nroot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'strips note markup to plain text for picker rows' {
        ConvertTo-NotePlainLine '- **09:13** — Met with Karen' | Should -Be '09:13  Met with Karen'
        ConvertTo-NotePlainLine '- a hand-written bullet'      | Should -Be 'a hand-written bullet'
        ConvertTo-NotePlainLine '## Meetings'                  | Should -Be 'Meetings'
        ConvertTo-NotePlainLine 'plain **bold** text'          | Should -Be 'plain bold text'
    }

    It 'lists only dated files, newest first' {
        New-Item -ItemType Directory -Path $nroot | Out-Null
        foreach ($n in '2026-05-25.md', '2026-09-18.md', '2026-09-10.md', 'Inbox.md', '2026-09-18.txt') {
            Set-Content -LiteralPath (Join-Path $nroot $n) -Value 'x'
        }
        (Get-NoteFile -Root $nroot).Name | Should -Be @('2026-09-18.md', '2026-09-10.md', '2026-05-25.md')
    }

    It 'returns nothing for a missing notes folder' {
        @(Get-NoteFile -Root $nroot).Count | Should -Be 0
    }

    It 'summarises a note without its date header or blank lines' {
        New-Item -ItemType Directory -Path $nroot | Out-Null
        Set-Content -LiteralPath (Join-Path $nroot '2026-09-10.md') -Encoding utf8 -Value "# 2026-09-10`n`n- **09:00** — First`n`n- **10:00** — Second"
        $s = @(Get-NoteSummary -File (Get-NoteFile -Root $nroot))
        $s.Count    | Should -Be 1
        $s[0].Date  | Should -Be ([datetime]'2026-09-10')
        $s[0].Lines | Should -Be @('09:00  First', '10:00  Second')
        $s[0].Hits.Count | Should -Be 0
    }

    It 'keeps only the days a query matches, case-insensitively and literally' {
        New-Item -ItemType Directory -Path $nroot | Out-Null
        Set-Content -LiteralPath (Join-Path $nroot '2026-09-10.md') -Encoding utf8 -Value "# 2026-09-10`n`n- **09:00** — Coffee with Karen`n- **10:00** — Wrote some c++"
        Set-Content -LiteralPath (Join-Path $nroot '2026-09-11.md') -Encoding utf8 -Value "# 2026-09-11`n`n- **09:00** — Nothing relevant"
        $files = Get-NoteFile -Root $nroot
        $s = @(Get-NoteSummary -File $files -Query 'KAREN')
        $s.Count   | Should -Be 1
        $s[0].Hits | Should -Be @('09:00  Coffee with Karen')
        # Regex metacharacters must not throw or change the meaning.
        @(Get-NoteSummary -File $files -Query 'c++').Count | Should -Be 1
    }

    It 'skips a file whose name is not a real date' {
        New-Item -ItemType Directory -Path $nroot | Out-Null
        Set-Content -LiteralPath (Join-Path $nroot '2026-13-45.md') -Value 'x'
        @(Get-NoteSummary -File (Get-NoteFile -Root $nroot)).Count | Should -Be 0
    }

    It 'appends a timestamped bullet under a daily header' {
        note Met with Karen 6>$null
        note Second thing 6>$null
        $content = Get-Content -LiteralPath $todayFile
        $content[0] | Should -Be "# $(Get-Date -Format 'yyyy-MM-dd')"
        $bullets = @($content | Where-Object { $_ -like '- *' })
        $bullets.Count | Should -Be 2
        $bullets[0]    | Should -Match '^- \*\*\d{2}:\d{2}\*\* — Met with Karen$'
    }

    It 'never creates the folder or file just to read today' {
        # The old no-args path created the note before opening it, which left a
        # header-only file behind for every day you merely looked.
        note 6>$null
        Test-Path -LiteralPath $nroot | Should -BeFalse
    }

    It 'prints today in the terminal instead of launching an app' {
        Mock Invoke-Item { }
        note Met with Karen 6>$null
        $out = Get-PickerPlainText ((today 6>&1 | ForEach-Object { "$_" }) -join "`n")
        $out | Should -Match (Get-Date).ToString('dddd', [cultureinfo]::InvariantCulture)
        $out | Should -Match 'Met with Karen'
        $out | Should -Not -Match '# \d{4}-\d{2}-\d{2}'
        Should -Invoke Invoke-Item -Times 0 -Exactly
    }

    It 'opens the app only with -Edit, appending first when given text' {
        Mock Invoke-Item { }
        note -Edit Fix this later 6>$null
        Should -Invoke Invoke-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -eq $todayFile }
        (Get-Content -LiteralPath $todayFile)[-1] | Should -Match '^- \*\*\d{2}:\d{2}\*\* — Fix this later$'
    }

    It 'notes offers the matching days and prints the one picked' {
        New-Item -ItemType Directory -Path $nroot | Out-Null
        Set-Content -LiteralPath (Join-Path $nroot '2026-09-10.md') -Encoding utf8 -Value "# 2026-09-10`n`n- **09:00** — Coffee with Karen`n- **11:00** — Karen again"
        Set-Content -LiteralPath (Join-Path $nroot '2026-09-11.md') -Encoding utf8 -Value "# 2026-09-11`n`n- **09:00** — Nothing relevant"
        Mock Show-Picker {
            $script:pickerRow    = Get-PickerPlainText (& $RenderRow $Items[0] 80)
            $script:pickerDetail = & $DetailRow $Items[0]
            $script:pickerCount  = $Items.Count
            $Items[0]
        }
        Mock Show-NoteFile { }
        notes karen
        $pickerCount  | Should -Be 1
        $pickerRow    | Should -Match '^2026-09-10  Thu  2 hits'
        $pickerDetail | Should -Be '09:00  Coffee with Karen  ·  11:00  Karen again'
        Should -Invoke Show-NoteFile -Times 1 -Exactly -ParameterFilter { $Path -like '*2026-09-10.md' }
    }

    It 'notes says so instead of opening an empty picker' {
        Mock Show-Picker { }
        notes 6>$null
        New-Item -ItemType Directory -Path $nroot | Out-Null
        Set-Content -LiteralPath (Join-Path $nroot '2026-09-10.md') -Value '# 2026-09-10'
        notes nothing-matches 6>$null
        Should -Invoke Show-Picker -Times 0 -Exactly
    }
}

Describe 'Profile load speed' {

    It 'does no expensive probing at load time' {
        # A Get-Module -ListAvailable scan, a first ConvertFrom-Json or an eager
        # Import-Module costs tens to hundreds of ms in every shell. Inside a
        # function or scriptblock they run on demand, which is fine; at the top
        # level of the loader or a Common/M365 file they run on every start.
        $profiles = Join-Path (Split-Path $PSScriptRoot -Parent) 'Profiles'
        $files = @(Join-Path $profiles 'pwsh-toolkit-profile.ps1') +
                 @(Get-ChildItem (Join-Path $profiles 'Common/*.ps1'), (Join-Path $profiles 'M365/*.ps1') | ForEach-Object { $_.FullName })
        $hits = foreach ($f in $files) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$null)
            foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                $name = $c.GetCommandName()
                $args_ = @($c.CommandElements | ForEach-Object { $_.Extent.Text })
                $expensive = ($name -eq 'Get-Module' -and $args_ -contains '-ListAvailable') -or
                             $name -in 'ConvertFrom-Json', 'Import-Module' -or
                             ($name -eq 'Get-Command' -and (Split-Path -Leaf $f) -eq 'pwsh-toolkit-profile.ps1' -and $args_ -notcontains 'oh-my-posh')
                if (-not $expensive) { continue }
                $deferred = $false
                for ($p = $c.Parent; $p; $p = $p.Parent) {
                    if ($p -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
                        $p -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { $deferred = $true; break }
                }
                if (-not $deferred) { '{0}:{1}  {2}' -f (Split-Path -Leaf $f), $c.Extent.StartLineNumber, $c.Extent.Text }
            }
        }
        $hits | Should -BeNullOrEmpty
    }

    It 'summarises timed runs as per-step medians, largest first' {
        $runs = @(
            , @([pscustomobject]@{ Name = 'config'; Ms = 10 }, [pscustomobject]@{ Name = 'A'; Ms = 5 })
            , @([pscustomobject]@{ Name = 'config'; Ms = 20 }, [pscustomobject]@{ Name = 'A'; Ms = 7 }, [pscustomobject]@{ Name = 'B'; Ms = 1 })
            , @([pscustomobject]@{ Name = 'config'; Ms = 30 }, [pscustomobject]@{ Name = 'A'; Ms = 6 })
        )
        $rows = @(ConvertTo-ProfileLoadSummary -Run $runs)
        $rows.Name | Should -Be @('config', 'A', 'B')
        $rows[0].MedianMs | Should -Be 20
        $rows[1].MedianMs | Should -Be 6
        $rows[2].MedianMs | Should -Be 0          # missing from two runs of three
        $rows[0].Share    | Should -Be ([math]::Round(20 / 28, 3))   # run totals 15, 28, 36
    }

    It 'reads the updater state with System.Text.Json, as 5.1 writes it' {
        $json = "{`r`n    ""Current"":  ""7.6.6"",`r`n    ""Staged"":  null,`r`n    ""StagedAt"":  null,`r`n    ""LastSuccess"":  ""2026-09-19T09:24:21.5478342Z"",`r`n    ""Bad"":  [`r`n`r`n            ]`r`n}"
        $s = Read-PwshUpdateState -Json $json
        $s.LastSuccess | Should -Be '2026-09-19T09:24:21.5478342Z'
        $s.Staged      | Should -BeNullOrEmpty
        (Read-PwshUpdateState -Json '{"Staged": 7}').Staged | Should -BeNullOrEmpty   # not a string
        (Read-PwshUpdateState -Json '{}').LastSuccess      | Should -BeNullOrEmpty
        { Read-PwshUpdateState -Json '{ nope' } | Should -Throw
    }

    It 'resolves NotesRoot on first use and caches it' {
        $saved = $script:Config.NotesRoot
        try {
            $script:Config.NotesRoot = $null
            Mock Resolve-NotesRoot { 'X:\Vault\Daily' }
            Get-NotesRoot | Should -Be 'X:\Vault\Daily'
            Get-NotesRoot | Should -Be 'X:\Vault\Daily'
            Should -Invoke Resolve-NotesRoot -Times 1 -Exactly
        } finally { $script:Config.NotesRoot = $saved }
    }

    It 'imports Terminal-Icons from ll only when the loader deferred it' {
        Mock Import-Module { }
        Mock Get-Module { }
        $saved = $script:DeferredTerminalIcons
        try {
            $script:DeferredTerminalIcons = $null
            Import-DeferredTerminalIcon
            Should -Invoke Import-Module -Times 0 -Exactly
            $script:DeferredTerminalIcons = $true
            Import-DeferredTerminalIcon
            Should -Invoke Import-Module -Times 1 -Exactly -ParameterFilter { $Name -eq 'Terminal-Icons' -and $Global }
        } finally { $script:DeferredTerminalIcons = $saved }
    }
}

Describe 'pwshup (profile side)' {

    It 'stays quiet while the updater is healthy' {
        $now = Get-Date
        Get-PwshUpdateWarning -State ([pscustomobject]@{ LastSuccess = $now.AddDays(-1).ToUniversalTime().ToString('o'); Staged = $null; StagedAt = $null }) -Now $now |
            Should -BeNullOrEmpty
    }

    It 'warns when no check has succeeded for a week' {
        $now = Get-Date
        Get-PwshUpdateWarning -State ([pscustomobject]@{ LastSuccess = $now.AddDays(-9).ToUniversalTime().ToString('o'); Staged = $null; StagedAt = $null }) -Now $now |
            Should -BeLike "*hasn't completed a check in 9 days*"
    }

    It 'warns when an update has waited a week for pwsh windows to close' {
        $now = Get-Date
        $state = [pscustomobject]@{ LastSuccess = $now.ToUniversalTime().ToString('o'); Staged = '7.7.1'; StagedAt = $now.AddDays(-8).ToUniversalTime().ToString('o') }
        Get-PwshUpdateWarning -State $state -Now $now | Should -BeLike '*7.7.1 has waited 8 days*-Force*'
    }

    It 'reads the DateTime values PowerShell 7 ConvertFrom-Json produces' {
        # The updater writes ISO strings under 5.1; pwsh parses them back into
        # DateTime. Both shapes must work.
        $now = Get-Date
        $state = '{"LastSuccess":"' + $now.AddDays(-10).ToUniversalTime().ToString('o') + '","Staged":null,"StagedAt":null}' | ConvertFrom-Json
        $state.LastSuccess | Should -BeOfType [datetime]
        Get-PwshUpdateWarning -State $state -Now $now | Should -BeLike '*10 days*'
    }

    It 'says nothing for a fresh install with no stamps yet' {
        Get-PwshUpdateWarning -State ([pscustomobject]@{ LastSuccess = $null; Staged = $null; StagedAt = $null }) | Should -BeNullOrEmpty
    }

    It 'points at pwshup -Uninstall as soon as an MSI has taken the 7 folder' {
        # The nightly run stops at its MSI check for good, so the stamp is
        # still fresh on day one; the cause, not a stall, is what to report.
        $now = Get-Date
        $state = [pscustomobject]@{ LastSuccess = $now.AddDays(-1).ToUniversalTime().ToString('o'); Staged = $null; StagedAt = $null }
        Get-PwshUpdateWarning -State $state -Now $now -Superseded | Should -BeLike '*left over*pwshup -Uninstall*'
        $state.LastSuccess = $now.AddDays(-14).ToUniversalTime().ToString('o')
        Get-PwshUpdateWarning -State $state -Now $now -Superseded | Should -Not -BeLike "*hasn't completed*"
    }

    Context 'Get-PwshupInvocation' {
        BeforeAll {
            $script:pwRoot = Join-Path ([IO.Path]::GetTempPath()) ('pwshup-ut-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
            $script:pwRepo = Join-Path $script:pwRoot 'repo.ps1'
            $null = New-Item -ItemType Directory -Path (Join-Path $script:pwRoot 'pwshup\updater')
            Set-Content -LiteralPath $script:pwRepo -Value '# repo'
            $script:pwInstalled = Join-Path $script:pwRoot 'pwshup\updater\Invoke-PwshUpdate.ps1'
        }
        AfterAll { Remove-Item -LiteralPath $script:pwRoot -Recurse -Force -ErrorAction SilentlyContinue }

        It 'runs the repo script for -Install, passing its options through' {
            $a = Get-PwshupInvocation -Mode Install -Parameters @{ Install = $true; Version = '7.6.5'; HealthcheckUrl = 'https://hc.example/x' } -RepoScript $script:pwRepo -Root $script:pwRoot
            $a[0..4] | Should -Be @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:pwRepo)
            ($a -join ' ') | Should -BeLike "*-Install -InstallRoot $($script:pwRoot) -Version 7.6.5 -HealthcheckUrl https://hc.example/x"
        }

        It 'refuses -Update until there is an installed copy to run' {
            Get-PwshupInvocation -Mode Update -Parameters @{ Update = $true } -RepoScript $script:pwRepo -Root $script:pwRoot 6>$null | Should -BeNullOrEmpty
        }

        It 'runs the installed copy (what the SYSTEM task runs) for -Update, never the repo' {
            Set-Content -LiteralPath $script:pwInstalled -Value '# installed'
            $a = Get-PwshupInvocation -Mode Update -Parameters @{ Update = $true; Force = [switch]$true; AllowMajor = [switch]$true } -RepoScript $script:pwRepo -Root $script:pwRoot
            $a[4] | Should -Be $script:pwInstalled
            $a | Should -Contain '-Force'
            $a | Should -Contain '-AllowMajor'
        }
    }
}

Describe 'j built-in destinations (Get-JumpStarter)' {

    BeforeEach {
        $script:savedJumpFolders = $script:JumpFolders
        $script:JumpFolders = @(Get-JumpStarter)
    }
    AfterEach { $script:JumpFolders = $script:savedJumpFolders }

    It 'lists only folders that exist, under unique one-word labels' {
        foreach ($f in $script:JumpFolders) {
            Test-Path -LiteralPath $f.Path -PathType Container | Should -BeTrue -Because "$($f.Label) -> $($f.Path)"
            # A space or parenthesis would split `j <label>` into more than one argument.
            $f.Label | Should -Not -Match '[\s()]'
        }
        $labels = @($script:JumpFolders.Label)
        @($labels | Select-Object -Unique).Count | Should -Be $labels.Count
    }

    It 'keeps the original starters first, so a direct jump still lands where it used to' {
        # First match on label OR path decides `j <text>`. ProgramData must beat
        # Program Files for `prog`, and LocalAppData must beat Roaming, whose
        # path (...\AppData\Roaming) also contains "appdata".
        Mock Invoke-JumpTo { }
        j prog
        Should -Invoke Invoke-JumpTo -Times 1 -Exactly -ParameterFilter { $Path -eq $env:ProgramData }
        j appdata
        Should -Invoke Invoke-JumpTo -Times 1 -Exactly -ParameterFilter { $Path -eq $env:LOCALAPPDATA }
        j temp
        $longTemp = [IO.DirectoryInfo]::new($env:TEMP).FullName
        Should -Invoke Invoke-JumpTo -Times 1 -Exactly -ParameterFilter { $Path -eq $longTemp }
        j x86
        Should -Invoke Invoke-JumpTo -Times 1 -Exactly -ParameterFilter { $Path -eq ${env:ProgramFiles(x86)} }
    }

    It 'drops a starter whose folder is missing or whose variable is unset' {
        $savedPublic = $env:PUBLIC
        $savedX86    = ${env:ProgramFiles(x86)}
        try {
            $env:PUBLIC = Join-Path ([IO.Path]::GetTempPath()) ("no-such-public-" + [Guid]::NewGuid().ToString('N'))
            ${env:ProgramFiles(x86)} = $null      # as on 32-bit Windows
            $labels = @(Get-JumpStarter).Label
            $labels | Should -Not -Contain 'PublicDesktop'
            $labels | Should -Not -Contain 'ProgramFilesX86'
            $labels | Should -Contain 'Home'
        } finally {
            $env:PUBLIC = $savedPublic
            ${env:ProgramFiles(x86)} = $savedX86
        }
    }

    It 'shows the long form of an 8.3 path such as a short %TEMP%' {
        $savedTemp = $env:TEMP
        try {
            # Build an 8.3 alias for the real temp folder when the volume has
            # short names; skip quietly where 8.3 generation is disabled.
            $short = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($savedTemp).ShortPath
            if ($short -eq [IO.DirectoryInfo]::new($savedTemp).FullName) { Set-ItResult -Skipped -Because 'no 8.3 names on this volume'; return }
            $env:TEMP = $short
            (@(Get-JumpStarter) | Where-Object Label -EQ 'Temp').Path | Should -Not -Match '~'
        } finally { $env:TEMP = $savedTemp }
    }

    It 'points ProgramFiles at the 64-bit folder even when the process sees (x86)' {
        # A 32-bit shell on 64-bit Windows gets ProgramFiles = the (x86) folder;
        # ProgramW6432 is the one that stays put.
        $savedPF = $env:ProgramFiles
        try {
            $env:ProgramFiles = ${env:ProgramFiles(x86)}
            (@(Get-JumpStarter) | Where-Object Label -EQ 'ProgramFiles').Path | Should -Be $env:ProgramW6432
        } finally { $env:ProgramFiles = $savedPF }
    }
}

Describe 'j bookmarks (-Add / -Remove)' {

    BeforeEach {
        # Isolate the store to a temp file and start from a known jump list, so
        # the dev's real %LOCALAPPDATA% bookmarks are never read or written.
        $script:savedBookmarkFile = $script:JumpBookmarkFile
        $script:JumpBookmarkFile  = Join-Path ([IO.Path]::GetTempPath()) ("jb-ut-" + [Guid]::NewGuid().ToString('N') + '.json')
        $script:savedJumpFolders  = $script:JumpFolders
        $script:JumpFolders = @(
            [pscustomobject]@{ Label = 'Home';      Path = $env:USERPROFILE }
            [pscustomobject]@{ Label = 'Downloads'; Path = (Join-Path $env:USERPROFILE 'Downloads') }
        )
        $script:bmdir = Join-Path ([IO.Path]::GetTempPath()) ("jb-dir-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $bmdir | Out-Null
    }
    AfterEach {
        Remove-Item -LiteralPath $script:JumpBookmarkFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $bmdir -Recurse -Force -ErrorAction SilentlyContinue
        $script:JumpBookmarkFile = $script:savedBookmarkFile
        $script:JumpFolders      = $script:savedJumpFolders
    }

    It 'adds the current directory, tagged as a user bookmark' {
        Push-Location $bmdir
        $expected = (Get-Location).Path        # Add uses Get-Location; compare like-for-like (8.3-safe)
        try { j -Add 6>$null } finally { Pop-Location }

        $leaf = Split-Path -Leaf $bmdir
        $hit  = @($script:JumpFolders | Where-Object { $_.Label -eq $leaf })
        $hit.Count     | Should -Be 1
        $hit[0].Source | Should -Be 'user'
        $hit[0].Path   | Should -Be $expected
    }

    It 'persists the bookmark so it reloads from disk on Sync' {
        j -Add $bmdir -Label vms 6>$null
        # Drop the in-memory user slice, then reload purely from the file.
        $script:JumpFolders = @($script:JumpFolders | Where-Object { $_.Source -ne 'user' })
        Sync-JumpBookmark
        (@($script:JumpFolders | Where-Object Label -EQ 'vms')).Path | Should -Be (Resolve-Path -LiteralPath $bmdir).Path
    }

    It 'uses a custom -Label when given' {
        j -Add $bmdir -Label myplace 6>$null
        @($script:JumpFolders).Label | Should -Contain 'myplace'
    }

    It 'rejects a path that is not a directory' {
        $file = Join-Path $bmdir 'a.txt'; Set-Content -LiteralPath $file -Value 'x'
        j -Add $file -Label nope 6>$null
        @(Get-JumpBookmark).Label | Should -Not -Contain 'nope'
    }

    It 'refuses to shadow a built-in label, and names the folder it clashes with' {
        Push-Location $bmdir
        try { $msg = (j -Add -Label Home 6>&1 | Out-String) } finally { Pop-Location }
        @(Get-JumpBookmark).Count | Should -Be 0                                     # nothing stored
        @($script:JumpFolders | Where-Object Label -EQ 'Home').Count | Should -Be 1  # built-in untouched
        $msg | Should -Match ([regex]::Escape($env:USERPROFILE))                     # message points at the existing target
    }

    It 're-adding a label repoints it (upsert, no duplicate)' {
        $other = Join-Path ([IO.Path]::GetTempPath()) ("jb-dir2-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $other | Out-Null
        try {
            j -Add $bmdir -Label spot 6>$null
            j -Add $other -Label spot 6>$null
            $hit = @(Get-JumpBookmark | Where-Object Label -EQ 'spot')
            $hit.Count   | Should -Be 1
            $hit[0].Path | Should -Be (Resolve-Path -LiteralPath $other).Path
        } finally { Remove-Item -LiteralPath $other -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'removes a bookmark by label' {
        j -Add $bmdir -Label gone 6>$null
        j -Remove gone 6>$null
        @(Get-JumpBookmark).Label                                    | Should -Not -Contain 'gone'
        @($script:JumpFolders | Where-Object Label -EQ 'gone').Count | Should -Be 0
    }

    It 'does not throw when removing an unknown label' {
        { j -Remove no-such-bookmark 6>$null } | Should -Not -Throw
    }

    It 'will not remove a built-in destination via -Remove' {
        j -Remove Home 6>$null
        @($script:JumpFolders | Where-Object Label -EQ 'Home').Count | Should -Be 1
    }

    It 'stores a single bookmark as a JSON array (stable on-disk shape)' {
        j -Add $bmdir -Label solo 6>$null
        $raw = Get-Content -Raw -LiteralPath $script:JumpBookmarkFile
        $raw.TrimStart()[0]              | Should -Be '['     # array, not a bare object
        @($raw | ConvertFrom-Json).Count | Should -Be 1
    }

    It 'refuses to overwrite an unreadable store on -Add (the no-clobber guard)' {
        # A corrupt (or locked) store must ABORT the add: reading it as an empty
        # list and saving would silently destroy every bookmark it still holds.
        Set-Content -LiteralPath $script:JumpBookmarkFile -Value '{ this is not json ]'
        j -Add $bmdir -Label newone 6>$null
        Get-Content -Raw -LiteralPath $script:JumpBookmarkFile | Should -Match 'this is not json'  # original bytes intact
    }

    It 'stores the provider path, not a PSDrive-qualified path' {
        # A bookmark taken inside a mapped PSDrive must survive into sessions
        # that don't have the drive.
        New-PSDrive -Name JBUT -PSProvider FileSystem -Root $bmdir | Out-Null
        try {
            Push-Location JBUT:\
            try { j -Add -Label psd 6>$null } finally { Pop-Location }
            $stored = (@(Get-JumpBookmark | Where-Object Label -EQ 'psd')).Path
            $stored.TrimEnd('\') | Should -Be ((Resolve-Path -LiteralPath $bmdir).Path.TrimEnd('\'))
        } finally { Remove-PSDrive JBUT -ErrorAction SilentlyContinue }
    }

    It 'rejects a non-filesystem container path (registry keys are containers too)' {
        j -Add HKCU:\Software -Label reg 6>$null
        @(Get-JumpBookmark).Label | Should -Not -Contain 'reg'
    }

    It 'labels a drive root without the trailing slash' {
        j -Add C:\ 6>$null
        @(Get-JumpBookmark).Label | Should -Contain 'C:'
    }

    It 'gives usage help instead of stalling when -Label is used without -Add' {
        { j -Label orphan 6>$null } | Should -Not -Throw     # was: mandatory-parameter prompt/binding error
        @(Get-JumpBookmark).Count | Should -Be 0
    }

    It 'appends user bookmarks after existing entries (never shadows in first-match)' {
        j -Add $bmdir -Label zzz-last 6>$null
        (@($script:JumpFolders).Label)[-1] | Should -Be 'zzz-last'
    }
}

Describe 'Format-SnippetPreview' {

    It 'takes the first non-blank line' {
        Format-SnippetPreview "  `n`nfirst real line`nsecond" | Should -Be 'first real line'
    }

    It 'collapses inner whitespace runs to single spaces' {
        Format-SnippetPreview "a`t`tb    c" | Should -Be 'a b c'
    }

    It 'returns empty for null/whitespace' {
        Format-SnippetPreview '' | Should -Be ''
        Format-SnippetPreview "   `n  " | Should -Be ''
    }
}

Describe 'Limit-ClipSnippet (trim policy)' {

    BeforeAll {
        # Build a snippet with a monotonic timestamp (higher index = newer), some
        # labeled. Defined in BeforeAll, not the Describe body, so it survives
        # Pester's discovery→run boundary and is visible to the It blocks.
        function New-Snip {
            param([int] $Index, [string] $Label)
            [pscustomobject]@{
                Label = $Label
                Text  = "text-$Index"
                Added = (Get-Date).AddMinutes($Index).ToString('o')
            }
        }
    }

    It 'keeps everything when under the cap, newest first' {
        $s = @(New-Snip 1; New-Snip 2; New-Snip 3)
        $r = @(Limit-ClipSnippet -Snippet $s -Max 100)
        $r.Count     | Should -Be 3
        $r[0].Text   | Should -Be 'text-3'   # newest first
        $r[-1].Text  | Should -Be 'text-1'
    }

    It 'drops the oldest UNLABELED entries past the cap' {
        $s = @(1..5 | ForEach-Object { New-Snip $_ })   # all unlabeled, 1 oldest .. 5 newest
        $r = @(Limit-ClipSnippet -Snippet $s -Max 3)
        $r.Count            | Should -Be 3
        @($r.Text)          | Should -Be @('text-5', 'text-4', 'text-3')   # kept newest 3
    }

    It 'never drops labeled favorites, even past the cap' {
        # Two labeled (old) + three unlabeled (newer); cap 3 must keep both labels.
        $s = @(
            (New-Snip 1 'keep-a'), (New-Snip 2 'keep-b'),
            (New-Snip 3), (New-Snip 4), (New-Snip 5)
        )
        $r = @(Limit-ClipSnippet -Snippet $s -Max 3)
        @($r | Where-Object Label).Label | Should -Be @('keep-b', 'keep-a')  # both survive (newest-first)
        $r.Count | Should -Be 3                                              # labels + newest 1 unlabeled
        @($r | Where-Object { -not $_.Label }).Text | Should -Be @('text-5')
    }
}

Describe 'cb snippet stash (-Add / -Remove / lookup)' {

    BeforeEach {
        # Isolate the store to a temp file so the dev's real snippets are untouched.
        $script:savedClipFile   = $script:ClipSnippetFile
        $script:ClipSnippetFile = Join-Path ([IO.Path]::GetTempPath()) ("cb-ut-" + [Guid]::NewGuid().ToString('N') + '.json')
    }
    AfterEach {
        Remove-Item -LiteralPath $script:ClipSnippetFile -Force -ErrorAction SilentlyContinue
        $script:ClipSnippetFile = $script:savedClipFile
    }

    It 'saves a labeled snippet' {
        Add-ClipSnippet -Text 'my signature' -Label sig 6>$null
        $hit = @(Get-ClipSnippet | Where-Object Label -EQ 'sig')
        $hit.Count   | Should -Be 1
        $hit[0].Text | Should -Be 'my signature'
    }

    It 're-using a label repoints it (upsert, no duplicate)' {
        Add-ClipSnippet -Text 'v1' -Label sig 6>$null
        Add-ClipSnippet -Text 'v2' -Label sig 6>$null
        $hit = @(Get-ClipSnippet | Where-Object Label -EQ 'sig')
        $hit.Count   | Should -Be 1
        $hit[0].Text | Should -Be 'v2'
    }

    It 'dedupes identical text instead of storing it twice' {
        Add-ClipSnippet -Text 'same words' 6>$null
        Add-ClipSnippet -Text 'same words' 6>$null
        @(Get-ClipSnippet | Where-Object Text -EQ 'same words').Count | Should -Be 1
    }

    It 'does not save empty/whitespace clipboard text' {
        Add-ClipSnippet -Text "   `n  " 6>$null
        @(Get-ClipSnippet).Count | Should -Be 0
    }

    It 'removes a snippet by label' {
        Add-ClipSnippet -Text 'x' -Label gone 6>$null
        Remove-ClipSnippet -Name gone 6>$null
        @(Get-ClipSnippet).Label | Should -Not -Contain 'gone'
    }

    It 'removes an UNLABELED snippet by content substring' {
        Add-ClipSnippet -Text 'the quick brown fox' 6>$null
        Remove-ClipSnippet -Name brown 6>$null
        @(Get-ClipSnippet).Count | Should -Be 0
    }

    It 'does not throw when removing an unknown snippet' {
        { Remove-ClipSnippet -Name nope 6>$null } | Should -Not -Throw
    }

    It 'stores a single snippet as a JSON array (stable on-disk shape)' {
        Add-ClipSnippet -Text 'solo' -Label one 6>$null
        $raw = Get-Content -Raw -LiteralPath $script:ClipSnippetFile
        $raw.TrimStart()[0]              | Should -Be '['
        @($raw | ConvertFrom-Json).Count | Should -Be 1
    }

    It 'refuses to overwrite an unreadable store on -Add (no-clobber guard)' {
        Set-Content -LiteralPath $script:ClipSnippetFile -Value '{ this is not json ]'
        Add-ClipSnippet -Text 'newone' -Label n 6>$null
        Get-Content -Raw -LiteralPath $script:ClipSnippetFile | Should -Match 'this is not json'
    }

    It 'tolerates a corrupt store on read (empty list, no throw)' {
        Set-Content -LiteralPath $script:ClipSnippetFile -Value 'not json at all'
        @(Get-ClipSnippet 3>$null).Count | Should -Be 0
    }

    It 'copies the first label/content match to the clipboard via cb <text>' {
        Add-ClipSnippet -Text 'you@example.com' -Label email 6>$null
        cb email 6>$null
        Get-Clipboard -Raw | Should -Be 'you@example.com'
    }

    It 'gives usage help instead of stalling when -Label is used without -Add' {
        { cb -Label orphan 6>$null } | Should -Not -Throw
        @(Get-ClipSnippet).Count | Should -Be 0
    }

    It 'keeps timestamps invariant-ISO across a read/save cycle under a comma-decimal culture' {
        # Regression: ConvertFrom-Json rehydrates our stored ISO stamp as a
        # [datetime]; a culture-formatted re-serialize (e.g. nb-NO "19.07.2026")
        # would then be unparseable and sort as MinValue. Run the whole cycle
        # under nb-NO to prove the stamp stays invariant ISO regardless.
        $orig = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]'nb-NO'
            Add-ClipSnippet -Text 'first'  -Label a 6>$null    # write
            Add-ClipSnippet -Text 'second' -Label b 6>$null    # read-back + re-save
            $raw = Get-Content -Raw -LiteralPath $script:ClipSnippetFile
            # Every Added value is ISO 8601 (yyyy-MM-ddT...), never dd.MM.yyyy.
            @([regex]::Matches($raw, '"Added":\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value }) |
                ForEach-Object { $_ | Should -Match '^\d{4}-\d{2}-\d{2}T' }
            # And they still parse (not MinValue) so ordering/age survive.
            @(Get-ClipSnippet | ForEach-Object { Convert-SnippetDate $_.Added }) |
                ForEach-Object { $_ | Should -BeGreaterThan ([datetime]::MinValue) }
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $orig
        }
    }
}

Describe 'cb tab completion' {

    BeforeEach {
        $script:savedClipFile   = $script:ClipSnippetFile
        $script:ClipSnippetFile = Join-Path ([IO.Path]::GetTempPath()) ("cbtc-ut-" + [Guid]::NewGuid().ToString('N') + '.json')
        Add-ClipSnippet -Text 'my signature block' -Label sig 6>$null
        Add-ClipSnippet -Text '123 Example St'     -Label 'home addr' 6>$null
        Add-ClipSnippet -Text 'an unlabeled blob'  6>$null   # no label -> not completed
    }
    AfterEach {
        Remove-Item -LiteralPath $script:ClipSnippetFile -Force -ErrorAction SilentlyContinue
        $script:ClipSnippetFile = $script:savedClipFile
    }

    It 'offers only labeled snippets on an empty word' {
        $r = @(& $script:ClipLabelCompleter 'cb' 'Match' '' $null @{})
        $r.Count           | Should -Be 2
        $r.ListItemText    | Should -Contain 'sig'
        $r.ListItemText    | Should -Contain 'home addr'
    }

    It 'matches labels by substring' {
        (& $script:ClipLabelCompleter 'cb' 'Match' 'addr' $null @{}).ListItemText | Should -Be 'home addr'
    }

    It 'shows the snippet preview as the tooltip' {
        (& $script:ClipLabelCompleter 'cb' 'Match' 'sig' $null @{}).ToolTip | Should -Be 'my signature block'
    }

    It 'quotes labels containing spaces so they bind as one argument' {
        (& $script:ClipLabelCompleter 'cb' 'Name' 'home' $null @{}).CompletionText | Should -Be "'home addr'"
    }

    It 'does not throw on wildcard metacharacters in the word' {
        { & $script:ClipLabelCompleter 'cb' 'Match' '[' $null @{} } | Should -Not -Throw
    }
}

Describe 'Repair-SnippetText (psnip -Repair)' {

    It 'turns curly quotes back into ASCII quotes' {
        # The failure this exists for: PowerShell reads a curly quote as an
        # ordinary character, so the "string" it looks like it opens never opens.
        Repair-SnippetText ([char]0x201C + 'hello' + [char]0x201D) | Should -Be '"hello"'
        Repair-SnippetText ([char]0x2018 + 'hi' + [char]0x2019)    | Should -Be "'hi'"
    }

    It 'turns a non-breaking space into a real space' {
        # Get-Process<NBSP>-Name is one token, hence one unknown command name.
        $nbsp = [char]0x00A0
        Repair-SnippetText "Get-Process${nbsp}-Name pwsh" | Should -Be 'Get-Process -Name pwsh'
    }

    It 'turns an en dash parameter prefix back into a hyphen' {
        # What copying out of Word or a blog post does to -Force.
        Repair-SnippetText ('Remove-Item x ' + [char]0x2013 + 'Force') | Should -Be 'Remove-Item x -Force'
    }

    It 'strips zero-width characters' {
        $zwsp = [char]0x200B
        Repair-SnippetText "Get-${zwsp}Date" | Should -Be 'Get-Date'
    }

    It 'strips bidi controls, which change what is seen rather than what parses' {
        # A right-to-left override makes the editor draw a line in an order the
        # parser never uses - the one substitution that defeats "read it first".
        $rlo = [char]0x202E
        Repair-SnippetText "abc${rlo}def" | Should -Be 'abcdef'
        Repair-SnippetText ('x' + [char]0x2066 + 'y' + [char]0x2069) | Should -Be 'xy'
    }

    It 'turns a minus sign and an em space back into ASCII' {
        Repair-SnippetText ('Remove-Item x ' + [char]0x2212 + 'Force') | Should -Be 'Remove-Item x -Force'
        Repair-SnippetText ('Get-Process' + [char]0x2003 + '-Name pwsh') | Should -Be 'Get-Process -Name pwsh'
    }

    It 'leaves clean ASCII untouched' {
        $clean = "function f {`n    'ok'`n}"
        Repair-SnippetText $clean | Should -Be $clean
    }

    It 'returns empty input unchanged rather than throwing' {
        { Repair-SnippetText '' }   | Should -Not -Throw
        { Repair-SnippetText $null } | Should -Not -Throw
    }
}

Describe 'Get-SnippetScratchPath' {

    BeforeEach {
        $script:snipTestRoot = Join-Path ([IO.Path]::GetTempPath()) ("snip-ut-" + [Guid]::NewGuid().ToString('N'))
    }
    AfterEach {
        Remove-Item -LiteralPath $script:snipTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'creates the scratch folder if it is missing' {
        $null = Get-SnippetScratchPath -Root $script:snipTestRoot
        Test-Path -LiteralPath $script:snipTestRoot | Should -BeTrue
    }

    It 'names the file from an invariant, sortable stamp' {
        $p = Get-SnippetScratchPath -Now ([datetime]'2026-09-20 14:30:07') -Root $script:snipTestRoot
        Split-Path $p -Leaf | Should -Be 'snip-20260920-143007.ps1'
    }

    It 'never returns a path that already exists (same-second collision)' {
        # Second resolution collides when psnip runs twice quickly; the second
        # call must not hand back the file the first one just opened.
        $now = [datetime]'2026-09-20 14:30:07'
        $a = Get-SnippetScratchPath -Now $now -Root $script:snipTestRoot
        Set-Content -LiteralPath $a -Value 'first'
        $b = Get-SnippetScratchPath -Now $now -Root $script:snipTestRoot
        $b | Should -Not -Be $a
        Split-Path $b -Leaf | Should -Be 'snip-20260920-143007-2.ps1'
    }

    It 'keeps the stamp invariant under a comma-decimal culture' {
        # Same class of bug as cb's timestamps: Get-Date -Format inserts
        # culture-specific separators, and this one lands in a file name.
        $orig = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]'nb-NO'
            $p = Get-SnippetScratchPath -Now ([datetime]'2026-09-20 14:30:07') -Root $script:snipTestRoot
            Split-Path $p -Leaf | Should -Be 'snip-20260920-143007.ps1'
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $orig
        }
    }
}

Describe 'Get-SnippetEditor' {

    BeforeEach { $script:savedSnipEditor = $script:SnipEditor; $script:SnipEditor = $null }
    AfterEach  { $script:SnipEditor = $script:savedSnipEditor }

    It 'always resolves to something runnable' {
        Get-SnippetEditor | Should -Not -BeNullOrEmpty
    }

    It 'falls back to Notepad when VS Code is nowhere to be found' {
        Mock Get-Command { } -ParameterFilter { $Name -eq 'code' }
        Mock Test-Path   { $false } -ParameterFilter { $LiteralPath -like '*Microsoft VS Code*' }
        Get-SnippetEditor | Should -Be 'notepad.exe'
    }

    It 'caches the resolved editor instead of probing again' {
        # A Get-Command miss costs ~70 ms; psnip is run repeatedly in a session.
        $script:SnipEditor = 'C:\fake\editor.exe'
        Mock Test-Path   { $true } -ParameterFilter { $LiteralPath -eq 'C:\fake\editor.exe' }
        Mock Get-Command { throw 'should not probe when cached' } -ParameterFilter { $Name -eq 'code' }
        Get-SnippetEditor | Should -Be 'C:\fake\editor.exe'
    }

    It 'drops a cached editor that has gone missing and falls back' {
        # VS Code uninstalled, or its updater briefly swapping bin\code.cmd: the
        # next call must re-resolve, not fail every call until a new shell.
        $script:SnipEditor = 'C:\gone\code.cmd'
        Mock Get-Command { } -ParameterFilter { $Name -eq 'code' }
        # Unfiltered on purpose: it must answer the cache re-validation AND the
        # two install-root probes, and a mocked cmdlet with only filtered mocks
        # throws on any call none of them match.
        Mock Test-Path   { $false }
        Get-SnippetEditor | Should -Be 'notepad.exe'
    }
}

Describe 'Start-SnippetEditor' {

    BeforeEach { $script:savedSnipEditor = $script:SnipEditor }
    AfterEach  { $script:SnipEditor = $script:savedSnipEditor }

    It 'warns and returns false rather than throwing when the editor is missing' {
        # By this point the snippet is already on disk; failing to open it is
        # an inconvenience, and psnip prints the path regardless.
        Mock Get-SnippetEditor { 'C:\nope\missing-editor-xyz.exe' }
        { Start-SnippetEditor -Path 'C:\some\file.ps1' 6>$null } | Should -Not -Throw
        (Start-SnippetEditor -Path 'C:\some\file.ps1' 6>$null)  | Should -BeFalse
    }
}

Describe 'psnip (clipboard -> scratch file)' {

    BeforeEach {
        $script:snipTestRoot = Join-Path ([IO.Path]::GetTempPath()) ("psnip-ut-" + [Guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:snipTestRoot -Force
        $script:written = $null
        # Keep the test off the real editor, the real %TEMP%\pwsh-snips, and the
        # dev's clipboard/history: psnip's own I/O is what's under test. The
        # production root is redirected EXPLICITLY - variable names are
        # case-insensitive, so a test variable spelled $script:snipRoot would
        # silently be the production $script:SnipRoot, and the -Clean test
        # below would only miss the real tree by accident.
        $script:savedSnipRoot = $script:SnipRoot
        $script:SnipRoot      = $script:snipTestRoot
        Mock Get-SnippetScratchPath { Join-Path $script:snipTestRoot 'snip-test.ps1' }
        Mock Start-SnippetEditor    { $true }
        Mock Out-HowCommand         { $script:written = $Command }
    }
    AfterEach {
        Remove-Item -LiteralPath $script:snipTestRoot -Recurse -Force -ErrorAction SilentlyContinue
        $script:SnipRoot = $script:savedSnipRoot
    }

    It 'writes the clipboard to the scratch file verbatim' {
        Mock Get-Clipboard { "function f {`n    'body'`n}" }
        psnip 6>$null
        $path = Join-Path $script:snipTestRoot 'snip-test.ps1'
        (Get-Content -Raw -LiteralPath $path).TrimEnd("`r", "`n") | Should -Be "function f {`n    'body'`n}"
    }

    It 'writes the file with a BOM so 5.1 and 7 read it the same way' {
        Mock Get-Clipboard { "'ae oe aa'" }
        psnip 6>$null
        $bytes = [IO.File]::ReadAllBytes((Join-Path $script:snipTestRoot 'snip-test.ps1'))
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
    }

    It 'offers a DOT-SOURCE line, not a call (functions must survive)' {
        # `& <path>` would define the snippet's functions in a child scope and
        # lose them on return - the whole point of pasting most snippets.
        Mock Get-Clipboard { 'function f { }' }
        psnip 6>$null
        $script:written | Should -BeLike ". '*snip-test.ps1'"
    }

    It 'writes nothing when the clipboard is empty' {
        Mock Get-Clipboard { '   ' }
        psnip 6>$null
        Test-Path -LiteralPath (Join-Path $script:snipTestRoot 'snip-test.ps1') | Should -BeFalse
    }

    It 'writes nothing when the clipboard is not text (Get-Clipboard throws)' {
        # An image or an Explorer file drop - the guard cb -Add already carries.
        Mock Get-Clipboard { throw 'clipboard does not contain text' }
        { psnip 6>$null } | Should -Not -Throw
        Test-Path -LiteralPath (Join-Path $script:snipTestRoot 'snip-test.ps1') | Should -BeFalse
    }

    It 'leaves typographic characters alone without -Repair' {
        Mock Get-Clipboard { [char]0x201C + 'x' + [char]0x201D }
        psnip 6>$null
        Get-Content -Raw -LiteralPath (Join-Path $script:snipTestRoot 'snip-test.ps1') | Should -Match ([char]0x201C)
    }

    It 'repairs them with -Repair' {
        Mock Get-Clipboard { [char]0x201C + 'x' + [char]0x201D }
        psnip -Repair 6>$null
        $raw = Get-Content -Raw -LiteralPath (Join-Path $script:snipTestRoot 'snip-test.ps1')
        $raw   | Should -Match '"x"'
        $raw   | Should -Not -Match ([char]0x201C)
    }

    It 'captures the file before the editor is touched' {
        # Ordering matters: a broken editor must cost a warning, never the
        # snippet. Start-SnippetEditor sees the file already on disk.
        Mock Get-Clipboard { 'Get-Date' }
        $script:existedAtLaunch = $false
        Mock Start-SnippetEditor { $script:existedAtLaunch = Test-Path -LiteralPath $Path; $true }
        psnip 6>$null
        $script:existedAtLaunch | Should -BeTrue
    }

    It 'leaves the clipboard alone when the write fails' {
        # The clipboard is the only copy of the snippet. A Set-Content failure
        # is non-terminating by default, and sailing past it would hand back a
        # dot-source line for a file that doesn't exist - and replace the
        # clipboard with it.
        Mock Get-Clipboard          { 'Get-Date' }
        Mock Get-SnippetScratchPath { Join-Path $script:snipTestRoot 'no-such-dir\snip-test.ps1' }
        { psnip 6>$null } | Should -Not -Throw
        Should -Not -Invoke Out-HowCommand
        Should -Not -Invoke Start-SnippetEditor
    }

    It 'escapes an apostrophe in the path of the dot-source line' {
        # C:\Users\O'Neil\... - the line is single-quoted, so the quote itself
        # is the only character that needs doubling, and it must be.
        $script:apostropheDir = Join-Path $script:snipTestRoot "o'neil"
        $null = New-Item -ItemType Directory -Path $script:apostropheDir -Force
        Mock Get-Clipboard          { 'Get-Date' }
        Mock Get-SnippetScratchPath { Join-Path $script:apostropheDir 'snip-test.ps1' }
        psnip 6>$null
        $expected = Join-Path $script:apostropheDir 'snip-test.ps1'
        $script:written | Should -Be ". '$($expected.Replace("'", "''"))'"
        # And what it hands back actually parses as one statement.
        $tokens = $null; $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($script:written, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    It 'does not count a trailing newline as a line' {
        # The exact clipboard shape psnip exists for: rendered-text copies end
        # in a newline, and "3 lines" for a two-line snippet would be wrong.
        Mock Get-Clipboard { "Get-Date`r`nGet-Host`r`n" }
        $out = psnip 6>&1 | Out-String
        $out | Should -Match '\b2 lines\b'
    }

    It 'never captures the clipboard on -List or -Clean' {
        # The parameter sets are mutually exclusive, so a management switch must
        # not also stash whatever happened to be on the clipboard.
        Mock Get-Clipboard { 'Get-Date' }
        psnip -List  6>$null
        psnip -Clean 6>$null
        Should -Not -Invoke Get-Clipboard
    }
}

Describe 'psnip -List / -Clean (scratch tree management)' {

    BeforeEach {
        $script:savedSnipRoot = $script:SnipRoot
        $script:SnipRoot = Join-Path ([IO.Path]::GetTempPath()) ("psniproot-ut-" + [Guid]::NewGuid().ToString('N'))
    }
    AfterEach {
        Remove-Item -LiteralPath $script:SnipRoot -Recurse -Force -ErrorAction SilentlyContinue
        $script:SnipRoot = $script:savedSnipRoot
    }

    It 'reports an empty tree rather than throwing' {
        { psnip -List  6>$null } | Should -Not -Throw
        { psnip -Clean 6>$null } | Should -Not -Throw
    }

    It 'lists a capture by name and first line' {
        $null = New-Item -ItemType Directory -Path $script:SnipRoot -Force
        Set-Content -LiteralPath (Join-Path $script:SnipRoot 'snip-20260920-143007.ps1') `
                    -Value "`n# leading blank line`nGet-Date"
        $out = psnip -List 6>&1 | Out-String
        $out | Should -Match 'snip-20260920-143007\.ps1'
        $out | Should -Match '# leading blank line'     # Format-SnippetPreview: first NON-BLANK line
    }

    It 'ignores files that are not captures' {
        $null = New-Item -ItemType Directory -Path $script:SnipRoot -Force
        Set-Content -LiteralPath (Join-Path $script:SnipRoot 'notes.txt') -Value 'unrelated'
        (psnip -List 6>&1 | Out-String) | Should -Not -Match 'notes\.txt'
    }

    It 'wipes the tree with -Clean' {
        $null = New-Item -ItemType Directory -Path $script:SnipRoot -Force
        Set-Content -LiteralPath (Join-Path $script:SnipRoot 'snip-x.ps1') -Value 'Get-Date'
        psnip -Clean 6>$null
        Test-Path -LiteralPath $script:SnipRoot | Should -BeFalse
    }

    It 'survives a locked capture instead of throwing' {
        # A snippet still open in an editor is the ordinary case for this
        # failing; it must report, not blow up the shell.
        $null = New-Item -ItemType Directory -Path $script:SnipRoot -Force
        $locked = Join-Path $script:SnipRoot 'snip-locked.ps1'
        Set-Content -LiteralPath $locked -Value 'Get-Date'
        $handle = [IO.File]::Open($locked, 'Open', 'Read', 'None')
        try {
            { psnip -Clean 6>$null } | Should -Not -Throw
        } finally {
            $handle.Dispose()
        }
    }
}

Describe 'Get-IntuneOverview dashboard render' {

    BeforeAll {
        $script:mock = [pscustomobject]@{
            Devices = @(
                [pscustomobject]@{ deviceName='PC-1'; operatingSystem='Windows'; complianceState='compliant';     lastSyncDateTime=(Get-Date).AddHours(-2) }
                [pscustomobject]@{ deviceName='PC-2'; operatingSystem='Windows'; complianceState='noncompliant';  lastSyncDateTime=(Get-Date).AddDays(-1) }
                [pscustomobject]@{ deviceName='PH-1'; operatingSystem='iOS';     complianceState='inGracePeriod'; lastSyncDateTime=(Get-Date).AddDays(-3) }
                [pscustomobject]@{ deviceName='PC-3'; operatingSystem='Windows'; complianceState='compliant';     lastSyncDateTime=(Get-Date).AddDays(-45) }
                [pscustomobject]@{ deviceName='MAC-1';operatingSystem='macOS';   complianceState='compliant';     lastSyncDateTime=$null }
            )
            Configs=3; CompliancePolicies=2; Catalog=$null; Apps=7; Tenant='contoso.com'; Generated=Get-Date
        }
        $script:html = ConvertTo-IntuneDashboardHtml -Data $script:mock
        $m = [regex]::Match($script:html,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>')
        $script:payload = $m.Groups[1].Value | ConvertFrom-Json
    }

    It 'maps compliance states to status buckets' {
        Get-ComplianceBucket 'compliant'     | Should -Be 'good'
        Get-ComplianceBucket 'inGracePeriod' | Should -Be 'warn'
        Get-ComplianceBucket 'noncompliant'  | Should -Be 'crit'
        Get-ComplianceBucket 'error'         | Should -Be 'crit'
        Get-ComplianceBucket 'somethingNew'  | Should -Be 'unknown'
    }

    It 'replaces the data placeholder' { $script:html | Should -Not -Match '__COCKPIT_DATA__' }

    It 'injects parseable JSON' { $script:payload | Should -Not -BeNullOrEmpty }

    It 'computes KPIs from the device set' {
        $script:payload.kpis.total         | Should -Be 5
        $script:payload.kpis.compliancePct | Should -Be 60   # 3 compliant of 5
        $script:payload.kpis.nonCompliant  | Should -Be 1
        $script:payload.kpis.stale         | Should -Be 2    # the 45-day + the never-synced
    }

    It 'aggregates compliance into ordered good/warn/crit buckets' {
        @($script:payload.compliance | ForEach-Object { $_.bucket }) | Should -Be @('good','warn','crit')
    }

    It 'passes an unavailable config count through as null' {
        ($script:payload.config | Where-Object label -EQ 'Settings Catalog').value | Should -BeNullOrEmpty
    }

    It 'neutralizes a script-tag breakout in a device name' {
        # Build the closing tag from char codes so no literal appears in the
        # test source (a literal one confuses Pester's block instrumentation).
        $lt = [char]0x3C; $gt = [char]0x3E
        $evil = 'X' + $lt + '/script' + $gt                     # X</script>
        $data2 = [pscustomobject]@{
            Devices=@([pscustomobject]@{ deviceName=$evil; operatingSystem='Windows'; complianceState='noncompliant'; lastSyncDateTime=(Get-Date) })
            Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $data2
        # The raw breakout sequence must not survive; the escaped form must.
        $rawSurvived = $h.Contains($evil)
        $escSurvived = $h.Contains('X' + [char]0x5C + 'u003c')  # X< present
        $rawSurvived | Should -Be $false
        $escSurvived | Should -Be $true
    }

    It 'does not throw on an empty device set' {
        $empty = [pscustomobject]@{ Devices=@(); Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        { ConvertTo-IntuneDashboardHtml -Data $empty } | Should -Not -Throw
    }

    It 'injects the snapshot exactly once' {
        # The template mentions the placeholder token in its prose comment too;
        # a bare .Replace once duplicated the whole payload into that comment.
        # "compliancePct" (quoted) exists only in the JSON, never in the markup/JS.
        [regex]::Matches($script:html, [regex]::Escape('"compliancePct"')).Count | Should -Be 1
    }

    It 'does not mark a device stale before 30 full days' {
        # 29 days 18 h: a nearest-int rounding of TotalDays says 30, the floor
        # says 29 — the device is not yet stale, and console/dashboard agree.
        $d = [pscustomobject]@{
            Devices=@([pscustomobject]@{ deviceName='EDGE-1'; operatingSystem='Windows'; complianceState='compliant'; lastSyncDateTime=(Get-Date).AddDays(-29).AddHours(-18) })
            Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $d
        $p = [regex]::Match($h,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>').Groups[1].Value | ConvertFrom-Json
        $p.kpis.stale | Should -Be 0
    }

    It 'renders a bare-null Devices property as zero devices, not one phantom' {
        $broken = [pscustomobject]@{ Devices=$null; Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $broken
        $p = [regex]::Match($h,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>').Groups[1].Value | ConvertFrom-Json
        $p.kpis.total | Should -Be 0
    }

    It 'carries the stale threshold in the payload for the template labels' {
        $script:payload.meta.staleDays | Should -Be 30
    }

    It 'buckets the headline percentage at the good/warn thresholds' {
        Get-CompliancePctBucket 100 | Should -Be 'good'
        Get-CompliancePctBucket 90  | Should -Be 'good'
        Get-CompliancePctBucket 89  | Should -Be 'warn'
        Get-CompliancePctBucket 75  | Should -Be 'warn'
        Get-CompliancePctBucket 74  | Should -Be 'crit'
        Get-CompliancePctBucket 0   | Should -Be 'crit'
    }

    It 'carries the headline bucket, so a mediocre percentage cannot render healthy' {
        # The hero tile and the donut center paint from this. Both used to be
        # hardcoded green, which made 60% look exactly like 100%.
        $script:payload.kpis.compliancePct    | Should -Be 60
        $script:payload.kpis.complianceBucket | Should -Be 'crit'
    }

    It 'reports no compliance signal for an empty tenant instead of a red 0%' {
        $empty = [pscustomobject]@{ Devices=@(); Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $empty
        $p = [regex]::Match($h,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>').Groups[1].Value | ConvertFrom-Json
        $p.kpis.complianceBucket | Should -Be 'unknown'
    }

    It 'names the failing policies on a non-compliant row' {
        $d = [pscustomobject]@{
            Devices = @([pscustomobject]@{ id='d1'; deviceName='PC-1'; operatingSystem='Windows'; complianceState='noncompliant'; lastSyncDateTime=(Get-Date) })
            ComplianceReasons = @{ 'd1' = @('Baseline - BitLocker') }
            Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $d
        $p = [regex]::Match($h,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>').Groups[1].Value | ConvertFrom-Json
        $p.nonCompliant[0].why | Should -Be ('Windows ' + [char]0xB7 + ' Baseline - BitLocker')
    }

    It 'counts the failing policies past the first two instead of overflowing the row' {
        $d = [pscustomobject]@{
            Devices = @([pscustomobject]@{ id='d1'; deviceName='PC-1'; operatingSystem='Windows'; complianceState='noncompliant'; lastSyncDateTime=(Get-Date) })
            ComplianceReasons = @{ 'd1' = @('A','B','C','D') }
            Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $d
        $p = [regex]::Match($h,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>').Groups[1].Value | ConvertFrom-Json
        $p.nonCompliant[0].why | Should -Be ('Windows ' + [char]0xB7 + ' A, B +2 more')
    }

    It 'falls back to the bare state when no reason is available' {
        # What every row said before the reason lookup existed — a device past
        # the lookup cap, or one whose lookup failed, still renders.
        $script:payload.nonCompliant[0].why | Should -Be ('Windows ' + [char]0xB7 + ' noncompliant')
    }

    It 'cross-references a device that is both stale and non-compliant' {
        # Same machine, two panels: each row says so, and the overlap is
        # counted so two tiles reading 1 and 1 do not imply two machines.
        $d = [pscustomobject]@{
            Devices = @([pscustomobject]@{ id='d1'; deviceName='PC-1'; operatingSystem='Windows'; complianceState='noncompliant'; lastSyncDateTime=(Get-Date).AddDays(-55).AddHours(-1) })
            Configs=$null;CompliancePolicies=$null;Catalog=$null;Apps=$null;Tenant='t';Generated=Get-Date }
        $h = ConvertTo-IntuneDashboardHtml -Data $d
        $p = [regex]::Match($h,'(?s)<script id="cockpit-data"[^>]*>(.*?)</script>').Groups[1].Value | ConvertFrom-Json
        $p.stale[0].why        | Should -BeLike '*non-compliant'
        $p.nonCompliant[0].why | Should -BeLike '*stale 55 d'
        $p.kpis.overlap        | Should -Be 1
    }

    It 'counts no overlap when the stale and non-compliant devices are different machines' {
        $script:payload.kpis.overlap | Should -Be 0
    }
}

Describe 'Get-IntuneOverviewData (mocked Graph)' {

    BeforeAll {
        # Stub the two Graph commands so Pester has something to Mock — the real
        # ones live in Microsoft.Graph.Authentication, which this suite must not
        # require. (On a dev box with the module installed, the function stubs
        # shadow the cmdlets, so the mocks win either way.)
        # The param block matters: Pester builds the mock's binding from this
        # signature, so the real calls' -Method/-Uri/-ErrorAction must bind.
        function Invoke-MgGraphRequest { param($Method, $Uri, $ErrorAction) throw "stub not mocked: $Method $Uri (ErrorAction=$ErrorAction)" }
        function Get-MgContext { }
    }

    It 'follows @odata.nextLink across pages' {
        Mock Invoke-MgGraphRequest {
            if ($Uri -like '*page2*') { @{ value = @(@{ id = 3 }) } }
            else { @{ value = @(@{ id = 1 }, @{ id = 2 }); '@odata.nextLink' = 'v1.0/x?page2' } }
        }
        @(Get-MgGraphAllPage -Uri 'v1.0/x').Count | Should -Be 3
    }

    It 'returns a structured Error (no throw, no console UX) when the device read fails' {
        Mock Get-MgContext { [pscustomobject]@{ Account = 'ga@contoso.com'; TenantId = 'tid' } }
        Mock Invoke-MgGraphRequest { throw "Insufficient privileges to complete the operation.`nSecond line of detail" }
        $r = Get-IntuneOverviewData
        $r.Error   | Should -Be 'Insufficient privileges to complete the operation.'
        $r.Devices | Should -BeNullOrEmpty
    }

    It 'keeps the config count when only the compliance-policy count fails' {
        # The two v1.0 counts fetch in separate try blocks — a throttled or
        # denied compliance-policy read must not blank a config count that
        # already succeeded (and vice versa).
        Mock Get-MgContext { [pscustomobject]@{ Account = 'ga@contoso.com'; TenantId = 'tid' } }
        Mock Invoke-MgGraphRequest {
            switch -Wildcard ($Uri) {
                '*managedDevices*'           { @{ value = @(@{ deviceName = 'PC-1'; operatingSystem = 'Windows'; complianceState = 'compliant'; lastSyncDateTime = (Get-Date) }) } }
                '*deviceConfigurations*'     { @{ value = @(@{ id = '1' }, @{ id = '2' }) } }
                '*deviceCompliancePolicies*' { throw '429 Too Many Requests' }
                '*configurationPolicies*'    { @{ value = @() } }
                '*mobileApps*'               { @{ value = @(@{ id = 'a' }) } }
            }
        }
        $r = Get-IntuneOverviewData
        $r.Error              | Should -BeNullOrEmpty
        $r.Configs            | Should -Be 2
        $r.CompliancePolicies | Should -BeNullOrEmpty   # failed -> null (unavailable)
        $r.Catalog            | Should -Be 0            # empty  -> 0 (a real count)
        $r.Apps               | Should -Be 1
        $r.Devices.Count      | Should -Be 1
    }

    It 'labels the tenant from the signed-in account domain' {
        Mock Get-MgContext { [pscustomobject]@{ Account = 'ga@contoso.com'; TenantId = 'tid-guid' } }
        Mock Invoke-MgGraphRequest { @{ value = @() } }
        (Get-IntuneOverviewData).Tenant | Should -Be 'contoso.com'
    }

    It 'falls back to the tenant id when no account is present (app-only session)' {
        Mock Get-MgContext { [pscustomobject]@{ Account = $null; TenantId = 'tid-guid' } }
        Mock Invoke-MgGraphRequest { @{ value = @() } }
        (Get-IntuneOverviewData).Tenant | Should -Be 'tid-guid'
    }

    It 'selects the device id, which every per-device follow-up is keyed on' {
        Mock Get-MgContext { [pscustomobject]@{ Account = 'ga@contoso.com'; TenantId = 'tid' } }
        Mock Invoke-MgGraphRequest { @{ value = @() } }
        $null = Get-IntuneOverviewData
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -ParameterFilter { $Uri -like '*managedDevices?*$select=id,*' }
    }

    It 'names only the policies a device is actually failing' {
        Mock Invoke-MgGraphRequest {
            @{ value = @(
                @{ displayName = 'Baseline - BitLocker';  state = 'nonCompliant' }
                @{ displayName = 'Baseline - Defender';   state = 'compliant' }
                @{ displayName = 'Baseline - Firewall';   state = 'notApplicable' }
                @{ displayName = 'Baseline - Remediated'; state = 'remediated' }
                @{ displayName = 'Baseline - Updates';    state = 'error' }
            ) }
        }
        $r = Get-DeviceComplianceReason -Devices @(
            [pscustomobject]@{ id = 'd1'; deviceName = 'PC-1'; complianceState = 'noncompliant' })
        $r['d1'] | Should -Be @('Baseline - BitLocker', 'Baseline - Updates')
    }

    It 'looks up only the devices that need remediation' {
        # Compliant and grace-period devices cost nothing, and a device with no
        # id cannot be looked up at all.
        Mock Invoke-MgGraphRequest { @{ value = @(@{ displayName = 'P'; state = 'nonCompliant' }) } }
        $r = Get-DeviceComplianceReason -Devices @(
            [pscustomobject]@{ id = 'd1'; deviceName = 'PC-1'; complianceState = 'compliant' }
            [pscustomobject]@{ id = 'd2'; deviceName = 'PC-2'; complianceState = 'noncompliant' }
            [pscustomobject]@{ id = 'd3'; deviceName = 'PC-3'; complianceState = 'inGracePeriod' }
            [pscustomobject]@{ deviceName = 'PC-4'; complianceState = 'noncompliant' })
        @($r.Keys) | Should -Be @('d2')
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly
    }

    It 'stops at the lookup cap rather than one round-trip per failing device' {
        Mock Invoke-MgGraphRequest { @{ value = @(@{ displayName = 'P'; state = 'nonCompliant' }) } }
        $many = 1..40 | ForEach-Object {
            [pscustomobject]@{ id = "d$_"; deviceName = "PC-$_"; complianceState = 'noncompliant' } }
        (Get-DeviceComplianceReason -Devices $many).Count | Should -Be 25
        Should -Invoke Invoke-MgGraphRequest -Times 25 -Exactly
    }

    It 'keeps the reasons that resolved when one device lookup fails' {
        Mock Invoke-MgGraphRequest {
            if ($Uri -like '*managedDevices/bad/*') { throw '403 Forbidden' }
            @{ value = @(@{ displayName = 'Baseline'; state = 'nonCompliant' }) }
        }
        $r = Get-DeviceComplianceReason -Devices @(
            [pscustomobject]@{ id = 'bad'; deviceName = 'PC-BAD'; complianceState = 'noncompliant' }
            [pscustomobject]@{ id = 'ok';  deviceName = 'PC-OK';  complianceState = 'noncompliant' })
        $r.ContainsKey('bad') | Should -Be $false
        $r['ok'] | Should -Be @('Baseline')
    }

    It 'returns an empty map (not a throw) when nothing is failing' {
        Mock Invoke-MgGraphRequest { throw 'should not be called' }
        (Get-DeviceComplianceReason -Devices @()).Count   | Should -Be 0
        (Get-DeviceComplianceReason -Devices $null).Count | Should -Be 0
    }
}

Describe 'Intune Win32 app content info (mocked Graph)' {

    BeforeAll {
        # Same stub-then-mock pattern as the overview-data suite above.
        function Invoke-MgGraphRequest { param($Method, $Uri, $ErrorAction) throw "stub not mocked: $Method $Uri (ErrorAction=$ErrorAction)" }
        function Get-MgContext { }

        Mock Get-MgContext { [pscustomobject]@{ TenantId = 'tid' } }
        Mock Invoke-MgGraphRequest {
            # PowerShell switch runs EVERY matching case — these wildcard
            # patterns overlap (a files URI also matches '*contentVersions*'
            # and '*mobileApps/a1*'), so each case must break.
            switch -Wildcard ($Uri) {
                '*contentVersions/1/files*' { @{ value = @(
                    @{ name = 'old.intunewin'; size = 1MB; sizeEncrypted = 1.1MB; uploadState = 'commitFileSuccess'; isCommitted = $true; createdDateTime = '2026-05-01' }
                ) }; break }
                '*contentVersions/2/files*' { @{ value = @(
                    @{ name = 'IntunePackage.intunewin'; size = 2MB; sizeEncrypted = 2.2MB; uploadState = 'commitFileSuccess'; isCommitted = $true; createdDateTime = '2026-07-01' }
                ) }; break }
                '*contentVersions*'         { @{ value = @(@{ id = '1' }, @{ id = '2' }) }; break }
                '*a1/installSummary*'       { @{ installedDeviceCount = 40; failedDeviceCount = 2; pendingInstallDeviceCount = 3; notInstalledDeviceCount = 5; notApplicableDeviceCount = 1 }; break }
                '*a1/relationships*'        { @{ value = @(
                    @{ '@odata.type' = '#microsoft.graph.win32LobAppSupersedence'; targetType = 'child';  supersedenceType = 'update';      targetDisplayName = '7-Zip 24.07' }
                    @{ '@odata.type' = '#microsoft.graph.win32LobAppDependency';   targetType = 'child';  dependencyType   = 'autoInstall'; targetDisplayName = 'VC++ Redistributable' }
                    @{ '@odata.type' = '#microsoft.graph.win32LobAppSupersedence'; targetType = 'parent';                                    targetDisplayName = '7-Zip 24.09' }
                ) }; break }
                '*a1/assignments*'          { @{ value = @(
                    @{ intent = 'required';  target = @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget';          groupId = 'g1' } }
                    @{ intent = 'available'; target = @{ '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget' } }
                    @{ intent = 'required';  target = @{ '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'; groupId = 'g1' } }
                ) }; break }
                '*groups/g1*'               { @{ displayName = 'Pilot Devices' }; break }
                '*mobileApps/a1*'           { @{
                    id = 'a1'; displayName = '7-Zip'; publisher = 'Igor Pavlov'; displayVersion = '24.08'
                    publishingState = 'published'; isAssigned = $true; fileName = '7z.intunewin'; setupFilePath = '7z.msi'
                    size = 2MB; committedContentVersion = '2'
                    installCommandLine = 'msiexec /i 7z.msi /qn'; uninstallCommandLine = 'msiexec /x {ABC} /qn'
                    installExperience = @{ runAsAccount = 'system'; deviceRestartBehavior = 'suppress'; maxRunTimeInMinutes = 60 }
                    returnCodes = @(@{ returnCode = 0; type = 'success' }, @{ returnCode = 3010; type = 'softReboot' })
                    msiInformation = @{ productCode = '{ABC}'; productVersion = '24.08'; upgradeCode = '{UPG}'; packageType = 'perMachine' }
                    allowedArchitectures = 'x64,arm64'; minimumSupportedWindowsRelease = 'Windows11_23H2'; minimumFreeDiskSpaceInMB = 500
                    rules = @(
                        @{ '@odata.type' = '#microsoft.graph.win32LobAppRegistryRule';   ruleType = 'detection';   keyPath = 'HKLM\Software\7zip'; valueName = 'Version'; operationType = 'string'; operator = 'greaterThanOrEqual'; comparisonValue = '24.08' }
                        @{ '@odata.type' = '#microsoft.graph.win32LobAppFileSystemRule'; ruleType = 'requirement'; path = 'C:\'; fileOrFolderName = 'pagefile.sys'; operationType = 'exists'; operator = 'notConfigured' }
                    )
                }; break }
                '*mobileApps?*'             { @{ value = @(
                    @{ id = 'a1'; displayName = '7-Zip';        publisher = 'Igor Pavlov'; displayVersion = '24.08'; fileName = '7z.intunewin';     size = 2MB;   committedContentVersion = '2'; lastModifiedDateTime = '2026-07-01' }
                    @{ id = 'a2'; displayName = 'Adobe Reader'; publisher = 'Adobe';       displayVersion = '25.1';  fileName = 'reader.intunewin'; size = 300MB; committedContentVersion = '1'; lastModifiedDateTime = '2026-06-15' }
                ) }; break }
            }
        }
    }

    It 'shapes the Win32 inventory with content-relevant fields' {
        $apps = @(Get-IntuneWin32App)
        $apps.Count | Should -Be 2
        $apps[0].SizeMB | Should -Be 2
        $apps[0].CommittedContentVersion | Should -Be '2'
    }

    It 'filters by display-name substring, case-insensitively' {
        @(Get-IntuneWin32App -Name 'reader').DisplayName | Should -Be 'Adobe Reader'
    }

    It 'expands only the committed content version by default' {
        $rows = @(Get-IntuneWin32AppContentInfo -Id 'a1')
        $rows.Count | Should -Be 1
        $rows[0].ContentVersion | Should -Be '2'
        $rows[0].IsCommittedVersion | Should -BeTrue
        $rows[0].EncryptedSizeMB | Should -Be 2.2
    }

    It 'walks every version with -AllVersions, exposing stale uploads' {
        $rows = @(Get-IntuneWin32AppContentInfo -Id 'a1' -AllVersions)
        $rows.Count | Should -Be 2
        @($rows | Where-Object IsCommittedVersion -EQ $false).FileName | Should -Be 'old.intunewin'
    }

    It 'accepts app ids from the pipeline by property name' {
        $rows = @(Get-IntuneWin32App -Name '7-zip' | Get-IntuneWin32AppContentInfo)
        $rows.Count | Should -Be 1
        $rows[0].AppId | Should -Be 'a1'
    }

    It 'warns instead of throwing when not connected' {
        Mock Get-MgContext { $null }
        $rows = @(Get-IntuneWin32App 3>$null)
        $rows | Should -BeNullOrEmpty
    }

    It 'assembles the full detail object' {
        $d = Get-IntuneWin32AppDetail -Id 'a1'
        $d.InstallContext | Should -Be 'system'
        $d.MaxRunTimeMin  | Should -Be 60
        $d.ReturnCodes    | Should -Contain '3010 softReboot'
        $d.MsiUpgradeCode | Should -Be '{UPG}'
        $d.Architectures  | Should -Be 'x64,arm64'
        $d.FailedDevices  | Should -Be 2
        $d.PendingDevices | Should -Be 3
    }

    It 'renders detection and requirement rules as readable one-liners' {
        $d = Get-IntuneWin32AppDetail -Id 'a1'
        $d.DetectionRules.Count | Should -Be 1
        $d.DetectionRules[0]    | Should -Be 'registry: HKLM\Software\7zip\Version (string) greaterThanOrEqual 24.08'
        $d.RequirementRules[0]  | Should -Be 'file: C:\pagefile.sys (exists)'
    }

    It 'phrases dependency and supersedence edges from this app''s viewpoint' {
        $d = Get-IntuneWin32AppDetail -Id 'a1'
        $arrow = [char]0x2192; $back = [char]0x2190
        $d.Relationships | Should -Contain "supersedes (update) $arrow 7-Zip 24.07"
        $d.Relationships | Should -Contain "depends on (autoInstall) $arrow VC++ Redistributable"
        $d.Relationships | Should -Contain "superseded by $back 7-Zip 24.09"
    }

    It 'resolves assignment groups once via the cache, exclusions negated' {
        $d = Get-IntuneWin32AppDetail -Id 'a1'
        $arrow = [char]0x2192
        $d.Assignments | Should -Contain "required $arrow Pilot Devices"
        $d.Assignments | Should -Contain "available $arrow All devices"
        $d.Assignments | Should -Contain "required $arrow NOT Pilot Devices"
        # Two assignments reference g1, but the per-invocation cache means one lookup.
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It -ParameterFilter { $Uri -like '*groups/*' }
    }

    It 'keeps rendering when a side read is denied' {
        Mock Invoke-MgGraphRequest {
            switch -Wildcard ($Uri) {
                '*installSummary*' { throw '403 Forbidden'; break }
                '*relationships*'  { @{ value = @() }; break }
                '*assignments*'    { @{ value = @() }; break }
                default            { @{ id = 'a1'; displayName = '7-Zip'; committedContentVersion = '2' } }
            }
        }
        $d = Get-IntuneWin32AppDetail -Id 'a1'
        $d.App | Should -Be '7-Zip'
        $d.FailedDevices | Should -BeNullOrEmpty
    }
}

Describe 'Intune assignments (mocked Graph)' {

    BeforeAll {
        # Same stub-then-mock pattern as the overview-data suite above.
        function Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType, $ErrorAction) throw "stub not mocked: $Method $Uri $ContentType $OutputType $Body (ErrorAction=$ErrorAction)" }
        function Get-MgContext { }

        # evaluateAssignmentFilter answers with a report rather than an OData
        # object (Columns, then Values as rows), read off an HttpResponseMessage.
        # Columns here are in a different order from the real one on purpose.
        function New-FilterReport {
            param([object[]] $Values = @())
            $json = @{
                TotalRowCount = $Values.Count
                Columns       = @(@{ Name = 'deviceName'; Type = 'String' }, @{ Name = 'deviceId'; Type = 'String' })
                Values        = $Values
            } | ConvertTo-Json -Depth 4 -Compress
            $response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
            $response.Content = [System.Net.Http.StringContent]::new($json)
            $response
        }

        Mock Get-MgContext { [pscustomobject]@{ TenantId = 'tid' } }
        Mock Write-Host { }   # the summary line; asserted where it matters
        Mock Invoke-MgGraphRequest {
            # g = the group under test, p = a group it belongs to, o = some
            # other group, au = an administrative unit it's also in, k = a
            # group that excludes devices from Kiosk.
            # Pat (pat@contoso.com) is in p and o; LAPTOP-1 is in g, p and k.
            $g  = 'aaaaaaaa-0000-0000-0000-000000000001'
            $p  = 'bbbbbbbb-0000-0000-0000-000000000002'
            $o  = 'cccccccc-0000-0000-0000-000000000003'
            $au = 'dddddddd-0000-0000-0000-000000000004'
            $k  = 'abababab-0000-0000-0000-00000000000a'
            $allDevices = '#microsoft.graph.allDevicesAssignmentTarget'
            $inc = '#microsoft.graph.groupAssignmentTarget'
            $exc = '#microsoft.graph.exclusionGroupAssignmentTarget'
            $grp = '#microsoft.graph.group'
            $laptop   = @{ id = 'eeeeeeee-0000-0000-0000-000000000005'; deviceId = 'ffffffff-0000-0000-0000-000000000006'
                           displayName = 'LAPTOP-1'; approximateLastSignInDateTime = '2026-11-01T08:00:00Z' }
            $notFound = 'Response status code does not indicate success: NotFound (Not Found).'
            # Every case breaks: switch runs EVERY matching case, and the
            # per-item URIs also match their collection's pattern.
            switch -Wildcard ($Uri) {
                '*groups/*/transitiveMemberOf*' { @{ value = @(
                    @{ '@odata.type' = $grp; id = $p; displayName = 'All Pilots' }
                    @{ '@odata.type' = '#microsoft.graph.administrativeUnit'; id = $au; displayName = 'Oslo' }
                ) }; break }
                '*users/*/transitiveMemberOf*' { @{ value = @(
                    @{ '@odata.type' = $grp; id = $p; displayName = 'All Pilots' }
                    @{ '@odata.type' = $grp; id = $o; displayName = 'Other' }
                ) }; break }
                '*devices/*/transitiveMemberOf*' { @{ value = @(
                    @{ '@odata.type' = $grp; id = $g; displayName = 'Pilot Devices' }
                    @{ '@odata.type' = $grp; id = $p; displayName = 'All Pilots' }
                    @{ '@odata.type' = $grp; id = $k; displayName = 'Kiosk Exclusions' }
                ) }; break }
                '*v1.0/users/*' {
                    if ($Uri -like '*pat%40contoso.com*') { @{ id = '77777777-0000-0000-0000-000000000007'; displayName = 'Pat Pilot'; userPrincipalName = 'pat@contoso.com' } }
                    else { throw $notFound }
                    break }
                # 1111... is LAPTOP-1's Intune device id; ffff... its Entra device id.
                '*managedDevices/*' {
                    if ($Uri -like '*11111111-0000*') { @{ azureADDeviceId = 'ffffffff-0000-0000-0000-000000000006' } } else { throw $notFound }
                    break }
                # By Entra device id: the live record, and a stale one left by a re-enrollment.
                '*managedDevices`?*' {
                    if ($Uri -like '*ffffffff-0000*') { @{ value = @(
                        @{ id = '12121212-0000-0000-0000-00000000000c'; deviceName = 'LAPTOP-1'; lastSyncDateTime = '2026-01-15T08:00:00Z' }
                        @{ id = '11111111-0000-0000-0000-000000000008'; deviceName = 'LAPTOP-1'; lastSyncDateTime = '2026-11-18T08:00:00Z' }) } }
                    else { @{ value = @() } }
                    break }
                # LAPTOP-1 runs Windows 10 and isn't a Cloud PC, so it matches
                # neither rule. Searching its name also finds LAPTOP-10, on
                # Windows 11, so a match has to be on the id.
                '*evaluateAssignmentFilter*' {
                    $rule = ($Body | ConvertFrom-Json).data.rule
                    # The stale record matches too: only the live one may count.
                    if ($rule -like '*osVersion*') { New-FilterReport @(
                        , @('LAPTOP-10', '22222222-0000-0000-0000-00000000000b')
                        , @('LAPTOP-1',  '12121212-0000-0000-0000-00000000000c')) }
                    else { New-FilterReport }
                    break }
                '*v1.0/devices/*' { if ($Uri -like '*eeeeeeee-0000*') { $laptop } else { throw $notFound }; break }
                '*v1.0/devices`?*' {
                    if ($Uri -like '*LAPTOP-1*' -or $Uri -like '*ffffffff-0000*') { @{ value = @($laptop) } }
                    elseif ($Uri -like '*TWIN-PC*') { @{ value = @(
                        @{ id = 'eeeeeeee-0000-0000-0000-000000000005'; displayName = 'TWIN-PC'; approximateLastSignInDateTime = '2026-11-01T08:00:00Z' }
                        @{ id = '99999999-0000-0000-0000-000000000009'; displayName = 'TWIN-PC' }) } }
                    else { @{ value = @() } }
                    break }
                '*v1.0/groups/*'   { @{ displayName = 'Pilot Devices' }; break }
                '*v1.0/groups*'    {
                    if ($Uri -like '*Pilot*')    { @{ value = @(@{ id = $g; displayName = 'Pilot Devices' }) } }
                    elseif ($Uri -like '*Twin*') { @{ value = @(@{ id = $g; displayName = 'Twin' }, @{ id = $o; displayName = 'Twin' }) } }
                    else                         { @{ value = @() } }
                    break }
                '*deviceConfigurations*' { @{ value = @(
                    @{ id = 'dc1'; displayName = 'Wi-Fi'; assignments = @(
                        @{ intent = 'apply'; target = @{ '@odata.type' = $inc; groupId = $g } }
                        @{ intent = 'apply'; target = @{ '@odata.type' = $inc; groupId = $o } }) }
                    @{ id = 'dc2'; displayName = 'VPN';   assignments = @(@{ target = @{ '@odata.type' = $exc; groupId = $g } }) }
                    @{ id = 'dc3'; displayName = 'Kiosk'; assignments = @(
                        @{ target = @{ '@odata.type' = $allDevices
                            deviceAndAppManagementAssignmentFilterId = 'f2'; deviceAndAppManagementAssignmentFilterType = 'exclude' } }
                        @{ target = @{ '@odata.type' = $exc; groupId = $k } }) }
                    @{ id = 'dc4'; displayName = 'Ring 1'; '@odata.type' = '#microsoft.graph.windowsUpdateForBusinessConfiguration'
                       assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $g } }) }
                ) }; break }
                '*configurationPolicies*' { @{ value = @(
                    @{ id = 'cp1'; name = 'BitLocker'; templateReference = @{ templateFamily = 'endpointSecurityDiskEncryption' }
                       assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $g
                        deviceAndAppManagementAssignmentFilterId = 'f1'; deviceAndAppManagementAssignmentFilterType = 'include' } }) }
                    @{ id = 'cp2'; name = 'Scoped'; assignments = @(@{ target = @{ '@odata.type' = '#microsoft.graph.scopeTagGroupAssignmentTarget'; groupId = $g } }) }
                    @{ id = 'cp3'; name = 'Edge'; templateReference = @{ templateFamily = 'none' }
                       assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $g
                        deviceAndAppManagementAssignmentFilterId = 'f2'; deviceAndAppManagementAssignmentFilterType = 'exclude' } }) }
                ) }; break }
                '*deviceEnrollmentConfigurations*' { @{ value = @(
                    @{ id = 'e1'; displayName = 'Pilot ESP'; deviceEnrollmentConfigurationType = 'windows10EnrollmentCompletionPageConfiguration'
                       assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $g } }) }
                    @{ id = 'e2'; displayName = 'All users and all devices'; deviceEnrollmentConfigurationType = 'windowsRestore'
                       assignments = @(@{ target = @{ '@odata.type' = $allDevices } }) }
                ) }; break }
                '*windowsQualityUpdatePolicies*' { @{ value = @(
                    @{ id = 'q1'; displayName = 'Hotpatch ring'; assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $g } }) }
                ) }; break }
                '*deviceHealthScripts*' { @{ value = @(
                    @{ id = 'r1'; displayName = 'Clear temp'; assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $p } }) }
                    @{ id = 'r2'; displayName = 'Fix VPN';    assignments = @(@{ target = @{ '@odata.type' = $exc; groupId = $p } }) }
                    @{ id = 'r3'; displayName = 'AU only';    assignments = @(@{ target = @{ '@odata.type' = $inc; groupId = $au } }) }
                ) }; break }
                '*deviceCompliancePolicies*' { throw "Response status code does not indicate success: Forbidden (Forbidden).`nmore detail"; break }
                '*intents/i1/assignments*' { @{ value = @(@{ target = @{ '@odata.type' = $inc; groupId = $g } }) }; break }
                '*intents*'                { @{ value = @(@{ id = 'i1'; displayName = 'Defender baseline' }) }; break }
                '*deviceManagementScripts/s1/assignments*' { @{ value = @(@{ target = @{ '@odata.type' = $inc; groupId = $g } }) }; break }
                '*deviceManagementScripts*' { @{ value = @(@{ id = 's1'; displayName = 'Set wallpaper' }) }; break }   # no assignments key: not expanded
                '*mobileApps*' { @{ value = @(
                    @{ id = 'a1'; displayName = '7-Zip'; '@odata.type' = '#microsoft.graph.win32LobApp'; assignments = @(
                        @{ intent = 'required';  target = @{ '@odata.type' = $inc; groupId = $g } }
                        @{ intent = 'uninstall'; target = @{ '@odata.type' = $exc; groupId = $g } }) }
                    @{ id = 'a2'; displayName = 'Company Portal'; '@odata.type' = '#microsoft.graph.someFutureApp'; assignments = @(
                        @{ intent = 'required'; target = @{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' } }) }
                    # Two pairs of same-named apps, only Pat's (through o): one
                    # pair told apart by version, one by the date added.
                    @{ id = 'a3'; displayName = 'Wireshark'; displayVersion = '4.4.5'; createdDateTime = '2025-03-21T12:00:00Z'
                       assignments = @(@{ intent = 'available'; target = @{ '@odata.type' = $inc; groupId = $o } }) }
                    @{ id = 'a4'; displayName = 'Wireshark'; displayVersion = '4.4.0'; createdDateTime = '2024-09-25T12:00:00Z'
                       assignments = @(@{ intent = 'available'; target = @{ '@odata.type' = $inc; groupId = $o } }) }
                    @{ id = 'a5'; displayName = 'Notepad++'; displayVersion = '8.6'; createdDateTime = '2024-01-10T12:00:00Z'
                       assignments = @(@{ intent = 'available'; target = @{ '@odata.type' = $inc; groupId = $o } }) }
                    @{ id = 'a6'; displayName = 'Notepad++'; displayVersion = '8.6'; createdDateTime = '2024-06-01T12:00:00Z'
                       assignments = @(@{ intent = 'available'; target = @{ '@odata.type' = $inc; groupId = $o } }) }
                ) }; break }
                '*assignmentFilters*' { @{ value = @(
                    @{ id = 'f1'; displayName = 'Windows 11 devices'; platform = 'windows10AndLater'; assignmentFilterManagementType = 'devices'
                       rule = '(device.osVersion -startsWith "10.0.22")' }
                    @{ id = 'f2'; displayName = 'All Cloud PCs'; platform = 'windows10AndLater'; assignmentFilterManagementType = 'devices'
                       rule = '(device.model -contains "Cloud PC")' }) }; break }
                default { @{ value = @() } }
            }
        }
    }

    It 'keeps only direct include and exclude assignments of the group' {
        $rows = @(Get-IntuneAssignment 'Pilot Devices' -WarningAction SilentlyContinue)
        # Not the other group's Wi-Fi assignment, All devices, the scope-tag
        # target, or anything that comes through the parent group.
        $rows.Count | Should -Be 11
        @($rows | Where-Object Assignment -EQ 'Include').Count | Should -Be 9
        @($rows | Where-Object Assignment -EQ 'Exclude').Name | Should -Be @('VPN', '7-Zip')   # by Type: Device configuration, Win32 app
        $rows.Name | Should -Not -Contain 'Kiosk'
        $rows.Name | Should -Not -Contain 'Scoped'
        $rows.Name | Should -Not -Contain 'Clear temp'
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter { "$Object" -eq 'Pilot Devices (aaaaaaaa-0000-0000-0000-000000000001): 9 included, 2 excluded' }
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like '*transitiveMemberOf*' }
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like '*evaluateAssignmentFilter' }   # filters are per device
    }

    It 'labels the kinds a surface holds, falling back to the surface' {
        $rows = @(Get-IntuneAssignment 'Pilot Devices' -WarningAction SilentlyContinue)
        $typeOf = { param($n) ($rows | Where-Object Name -EQ $n).Type }
        & $typeOf 'Ring 1'    | Should -Be 'Update ring'
        & $typeOf 'Wi-Fi'     | Should -Be 'Device configuration'   # its 'apply' intent says nothing, so it's left off
        & $typeOf 'BitLocker' | Should -Be 'Endpoint security (Disk encryption)'
        & $typeOf 'Edge'      | Should -Be 'Settings catalog'
        & $typeOf 'Pilot ESP' | Should -Be 'Enrollment status page'
        & $typeOf 'Hotpatch ring' | Should -Be 'Quality update policy'
    }

    It 'adds what comes through a parent group with -Inherited, under the parent' {
        $rows = @(Get-IntuneAssignment 'Pilot Devices' -Inherited -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 13
        $clear = $rows | Where-Object Name -EQ 'Clear temp'
        $clear.Assignment | Should -Be 'Include'
        $clear.Group      | Should -Be 'All Pilots'
        $clear.GroupId    | Should -Be 'bbbbbbbb-0000-0000-0000-000000000002'
        $vpnFix = $rows | Where-Object Name -EQ 'Fix VPN'
        $vpnFix.Assignment | Should -Be 'Exclude'
        $vpnFix.Group      | Should -Be 'All Pilots'
        ($rows | Where-Object Name -EQ 'VPN').Group | Should -Be 'Pilot Devices'   # direct rows unchanged
        $rows.Name | Should -Not -Contain 'AU only'   # an administrative unit isn't a parent group
        # The group's own rows first, then the parent's.
        @($rows.Group | Select-Object -Unique) | Should -Be @('Pilot Devices', 'All Pilots')
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter {
            "$Object" -eq 'Pilot Devices (aaaaaaaa-0000-0000-0000-000000000001): 10 included, 3 excluded (2 inherited); not listed: 1 to All users, 2 to All devices' }
    }

    It 'falls back to direct assignments when the parent groups cannot be read' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Uri -like '*transitiveMemberOf*' } { throw 'Forbidden' }
        $rows = @(Get-IntuneAssignment 'Pilot Devices' -Inherited -WarningAction SilentlyContinue -WarningVariable w)
        $rows.Count | Should -Be 11
        "$w" | Should -BeLike "*Couldn't read the groups Pilot Devices belongs to*"
    }

    It 'lists what reaches a user: through their groups, and All users' {
        $rows = @(Get-IntuneAssignment -User pat@contoso.com -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 8
        $byName = @{}; foreach ($r in $rows) { $byName[$r.Name] = "$($r.Assignment) via $($r.Group)" }
        $byName['Clear temp'] | Should -Be 'Include via All Pilots'
        $byName['Fix VPN']    | Should -Be 'Exclude via All Pilots'
        $byName['Wi-Fi']      | Should -Be 'Include via Other'
        $portal = $rows | Where-Object Name -EQ 'Company Portal'
        $portal.Assignment | Should -Be 'Include'
        $portal.Group      | Should -Be 'All users'
        $portal.GroupId    | Should -BeNullOrEmpty
        $portal.Type       | Should -Be 'App (required)'   # an app kind not in the table keeps the plain label
        $rows.Name | Should -Not -Contain 'Kiosk'   # All devices doesn't reach a user
        # Groups by name, All users last.
        @($rows.Group | Select-Object -Unique) | Should -Be @('All Pilots', 'Other', 'All users')
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter {
            "$Object" -eq 'Pat Pilot (pat@contoso.com): 7 included, 1 excluded (member of 2 groups)' }
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like '*evaluateAssignmentFilter' }   # a user's devices can differ
    }

    It 'tells same-named apps apart by version, or by date added where the versions match' {
        $rows  = @(Get-IntuneAssignment -User pat@contoso.com -WarningAction SilentlyContinue)
        $names = @($rows | Where-Object Group -EQ 'Other' | Where-Object Type -Like 'App*').Name
        $names | Should -Be @('Notepad++ (added 2024-01-10)', 'Notepad++ (added 2024-06-01)', 'Wireshark 4.4.0', 'Wireshark 4.4.5')
        $rows.Name | Should -Contain 'Company Portal'   # a name only one app has stays as it is
    }

    It 'stops when the user cannot be found' {
        { Get-IntuneAssignment -User nobody@contoso.com -ErrorAction Stop } | Should -Throw "*Couldn't find user 'nobody@contoso.com'*"
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like 'beta/*' }
    }

    It 'lists what reaches a device: through its groups, and All devices' {
        $rows = @(Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 16   # g's 11, p's 2, Kiosk and its exclusion, the backup default
        $vpn = $rows | Where-Object Name -EQ 'VPN'
        $vpn.Assignment | Should -Be 'Exclude'
        $vpn.Group      | Should -Be 'Pilot Devices'
        @($rows | Where-Object Name -EQ 'Kiosk' | ForEach-Object { "$($_.Assignment) via $($_.Group)" }) |
            Should -Be @('Exclude via Kiosk Exclusions', 'Include via All devices')
        ($rows | Where-Object Name -EQ 'All users and all devices').Type | Should -Be 'Windows backup and restore'
        $rows.Name | Should -Not -Contain 'Company Portal'   # All users doesn't reach a device
        # Groups by name, All devices last.
        @($rows.Group | Select-Object -Unique) | Should -Be @('All Pilots', 'Kiosk Exclusions', 'Pilot Devices', 'All devices')
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter {
            "$Object" -eq 'LAPTOP-1 (eeeeeeee-0000-0000-0000-000000000005): 12 included (1 filtered out), 4 excluded (member of 3 groups)' }
    }

    It 'names a policy that both includes and excludes the subject' {
        $null = Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue
        # Kiosk: All devices includes it, Kiosk Exclusions excludes it. 7-Zip's
        # required include and uninstall exclude are different intents, so no.
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter {
            "$Object" -eq 'Both included and excluded, so the exclusion wins: Kiosk' }
    }

    It 'checks each assignment filter against the device, matching on its live Intune record' {
        $rows = @(Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue)
        # BitLocker: only Windows 11 devices. The search also returns LAPTOP-10
        # and LAPTOP-1's stale record, and neither is this device.
        $bitLocker = $rows | Where-Object Name -EQ 'BitLocker'
        $bitLocker.FilteredOut | Should -Be $true
        $bitLocker.Assignment  | Should -Be 'Include'   # the property stays; only the table says Filtered out
        $bitLocker.FilterType  | Should -Be 'include'
        # Edge: except Cloud PCs, which it isn't, so Edge still applies.
        ($rows | Where-Object Name -EQ 'Edge').FilteredOut | Should -Be $false
        ($rows | Where-Object Name -EQ 'VPN').FilteredOut  | Should -BeNullOrEmpty   # no filter, nothing to check
        # One call per filter (f2 is on Edge and Kiosk), by the live record's name.
        Should -Invoke Invoke-MgGraphRequest -Times 2 -Exactly -Scope It -ParameterFilter { $Uri -like '*evaluateAssignmentFilter' }
        Should -Invoke Invoke-MgGraphRequest -Times 2 -Exactly -Scope It -ParameterFilter {
            $Uri -like '*evaluateAssignmentFilter' -and $OutputType -eq 'HttpResponseMessage' -and ($Body | ConvertFrom-Json).data.search -eq 'LAPTOP-1' }
        $line = ($rows | Out-String -Width 200) -split '\r?\n' | Where-Object { $_ -match 'BitLocker' }
        $line | Should -Match 'Filtered out\s+only Windows 11 devices'
    }

    It 'rules the device out where an except filter matches, and drops that include from the conflict line' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Uri -like '*evaluateAssignmentFilter' } {
            New-FilterReport @(, @('LAPTOP-1', '11111111-0000-0000-0000-000000000008')) }
        $rows = @(Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue)
        ($rows | Where-Object Name -EQ 'BitLocker').FilteredOut | Should -Be $false
        ($rows | Where-Object Name -EQ 'Edge').FilteredOut      | Should -Be $true
        # Kiosk's All devices include is ruled out too, so there's no longer an
        # include for its exclusion to win over.
        ($rows | Where-Object { $_.Name -eq 'Kiosk' -and $_.Assignment -eq 'Include' }).FilteredOut | Should -Be $true
        Should -Invoke Write-Host -Times 0 -Exactly -Scope It -ParameterFilter { "$Object" -like 'Both included and excluded*' }
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter {
            "$Object" -eq 'LAPTOP-1 (eeeeeeee-0000-0000-0000-000000000005): 12 included (2 filtered out), 4 excluded (member of 3 groups)' }
    }

    It 'leaves a row unmarked and names the filter when the check fails' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Uri -like '*evaluateAssignmentFilter' -and $Body -like '*osVersion*' } {
            throw "Response status code does not indicate success: BadRequest (Bad Request).`nmore detail" }
        $rows = @(Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue -WarningVariable w)
        ($rows | Where-Object Name -EQ 'BitLocker').FilteredOut | Should -BeNullOrEmpty
        ($rows | Where-Object Name -EQ 'Edge').FilteredOut      | Should -Be $false   # the other filter is still checked
        "$w" | Should -BeLike "*Couldn't check these assignment filters against LAPTOP-1, so their rows aren't marked: Windows 11 devices (Response status code does not indicate success: BadRequest (Bad Request).)*"
        Should -Invoke Write-Host -Times 1 -Exactly -Scope It -ParameterFilter {
            "$Object" -eq 'LAPTOP-1 (eeeeeeee-0000-0000-0000-000000000005): 12 included, 4 excluded (member of 3 groups)' }
    }

    It 'checks no filters, and says so, when the device has no Intune record' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Uri -like '*managedDevices`?*' } { @{ value = @() } }
        $rows = @(Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue -WarningVariable w)
        @($rows | Where-Object { $null -ne $_.FilteredOut }).Count | Should -Be 0
        "$w" | Should -BeLike "*LAPTOP-1 has no Intune record, so its assignment filters weren't checked.*"
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like '*evaluateAssignmentFilter' }
    }

    It 'says nothing about conflicts when there are none' {
        $null = Get-IntuneAssignment -User pat@contoso.com -WarningAction SilentlyContinue
        Should -Invoke Write-Host -Times 0 -Exactly -Scope It -ParameterFilter { "$Object" -like 'Both included and excluded*' }
    }

    It 'finds a device by its Intune device id' {
        $rows = @(Get-IntuneAssignment -Device '11111111-0000-0000-0000-000000000008' -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 16
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It -ParameterFilter { $Uri -like '*devices/eeeeeeee-0000-0000-0000-000000000005/transitiveMemberOf' }
    }

    It 'stops with the candidate ids and last sign-ins when a device name is ambiguous' {
        { Get-IntuneAssignment -Device TWIN-PC -ErrorAction Stop } |
            Should -Throw '*eeeeeeee-0000-0000-0000-000000000005 (last sign-in 2026-11-01), 99999999-0000-0000-0000-000000000009 (last sign-in never)*'
    }

    It 'reads assignments per item where the collection did not expand them' {
        $null = Get-IntuneAssignment 'Pilot Devices' -WarningAction SilentlyContinue
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It -ParameterFilter { $Uri -like '*deviceManagementScripts/s1/assignments' }
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It -ParameterFilter { $Uri -like '*intents/i1/assignments' }
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like '*intents?*expand*' }
    }

    It 'puts the app kind and intent in Type and names the assignment filter' {
        $rows = @(Get-IntuneAssignment 'Pilot Devices' -WarningAction SilentlyContinue)
        @($rows | Where-Object Name -EQ '7-Zip').Type | Should -Be @('Win32 app (required)', 'Win32 app (uninstall)')
        @($rows | Where-Object Name -EQ 'Wi-Fi').Intent | Should -Be 'apply'   # kept on the row, just not in Type
        # Mode first, so a narrow console truncates the name, not the mode.
        ($rows | Where-Object Name -EQ 'BitLocker').Filter | Should -Be 'only Windows 11 devices'
        ($rows | Where-Object Name -EQ 'Edge').Filter      | Should -Be 'except All Cloud PCs'
        ($rows | Where-Object Name -EQ 'VPN').Filter | Should -BeNullOrEmpty
    }

    It 'names a surface it could not read instead of skipping it silently' {
        $rows = @(Get-IntuneAssignment 'Pilot Devices' -WarningAction SilentlyContinue -WarningVariable w)
        "$w" | Should -BeLike '*Compliance (Response status code does not indicate success: Forbidden (Forbidden).)*'
        $rows.Count | Should -Be 11   # the other surfaces still come back
    }

    It 'renders as a table grouped under each group, with the group name in the heading' {
        $rows = @(Get-IntuneAssignment -Device LAPTOP-1 -WarningAction SilentlyContinue)
        $rows[0].PSObject.TypeNames[0] | Should -Be 'PwshToolkit.IntuneAssignment'
        $lines = ($rows | Out-String -Width 200) -split '\r?\n'
        @($lines | Where-Object { $_ -match '^\s+Group: (.+)$' } | ForEach-Object { $Matches[1].Trim() }) |
            Should -Be @('All Pilots', 'Kiosk Exclusions', 'Pilot Devices', 'All devices')
        @($lines | Where-Object { $_ -match '^Type\s+Name\s+Assignment\s+Filter\s*$' }).Count | Should -Be 4
    }

    It 'stops with the candidate ids when a display name is ambiguous' {
        { Get-IntuneAssignment 'Twin' -ErrorAction Stop } |
            Should -Throw '*aaaaaaaa-0000-0000-0000-000000000001, cccccccc-0000-0000-0000-000000000003*'
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like 'beta/*' }
    }

    It 'escapes a name for both OData and the query string' {
        { Get-IntuneAssignment "O'Brien & Co" -ErrorAction Stop } | Should -Throw "*No group is named*"
        Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It -ParameterFilter { $Uri -like '*%27O%27%27Brien%20%26%20Co%27*' }
    }

    It 'takes an object id as-is, without a name search' {
        $rows = @(Get-IntuneAssignment 'AAAAAAAA-0000-0000-0000-000000000001' -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 11
        $rows[0].Group | Should -Be 'Pilot Devices'
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It -ParameterFilter { $Uri -like '*groups`?*' }   # `? = a literal ?, not the wildcard
    }

    It 'warns instead of throwing when not connected' {
        Mock Get-MgContext { $null }
        @(Get-IntuneAssignment 'Pilot Devices' 3>$null) | Should -BeNullOrEmpty
        Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -Scope It
    }
}

Describe 'j tab completion' {

    BeforeEach {
        $script:savedJumpFolders = $script:JumpFolders
        $script:JumpFolders = @(
            [pscustomobject]@{ Label = 'Home';         Path = $env:USERPROFILE }
            [pscustomobject]@{ Label = 'Downloads';    Path = (Join-Path $env:USERPROFILE 'Downloads') }
            [pscustomobject]@{ Label = 'LocalAppData'; Path = $env:LOCALAPPDATA }
            [pscustomobject]@{ Label = 'My Repo';      Path = 'C:\GitHub\repo'; Source = 'user' }
        )
    }
    AfterEach { $script:JumpFolders = $script:savedJumpFolders }

    It 'offers every label on an empty word' {
        @(& $script:JumpLabelCompleter 'j' 'Match' '' $null @{}).Count | Should -Be 4
    }

    It 'matches by substring, mirroring j''s own lookup' {
        $r = @(& $script:JumpLabelCompleter 'j' 'Match' 'lo' $null @{})   # down'lo'ads + 'lo'calappdata
        $r.ListItemText | Should -Contain 'Downloads'
        $r.ListItemText | Should -Contain 'LocalAppData'
        $r.ListItemText | Should -Not -Contain 'Home'
    }

    It 'shows the destination path as the tooltip' {
        (& $script:JumpLabelCompleter 'j' 'Match' 'Home' $null @{}).ToolTip | Should -Be $env:USERPROFILE
    }

    It 'completes only user bookmarks for -Remove (the Name parameter)' {
        $r = @(& $script:JumpLabelCompleter 'j' 'Name' '' $null @{})
        $r.Count            | Should -Be 1
        $r[0].ListItemText  | Should -Be 'My Repo'
    }

    It 'quotes labels containing spaces so they bind as one argument' {
        (& $script:JumpLabelCompleter 'j' 'Name' 'repo' $null @{}).CompletionText | Should -Be "'My Repo'"
    }

    It 'does not throw on wildcard metacharacters in the word' {
        { & $script:JumpLabelCompleter 'j' 'Match' '[' $null @{} } | Should -Not -Throw
    }

    It 'is wired into TabExpansion2 end-to-end' {
        $r = TabExpansion2 -inputScript 'j down' -cursorColumn 6
        @($r.CompletionMatches).ListItemText | Should -Contain 'Downloads'
    }
}

Describe 'Get-PickerPlainText (ANSI-aware width math)' {

    It 'strips SGR color sequences, keeping the visible text' {
        Get-PickerPlainText "`e[32mgreen`e[0m and `e[90mgray`e[0m" | Should -Be 'green and gray'
    }

    It 'strips multi-parameter sequences (the cursor-bar codes)' {
        Get-PickerPlainText "`e[30;46mhighlighted`e[0m" | Should -Be 'highlighted'
    }

    It 'returns plain strings unchanged' {
        Get-PickerPlainText 'no codes here' | Should -Be 'no codes here'
    }

    It 'handles empty and null input' {
        Get-PickerPlainText ''    | Should -Be ''
        Get-PickerPlainText $null | Should -Be ''
    }

    It 'visible length drives padding math (colored text is shorter than raw)' {
        $raw = "`e[33m(main)`e[0m"
        (Get-PickerPlainText $raw).Length | Should -Be 6
        $raw.Length                       | Should -BeGreaterThan 6
    }
}

Describe 'Get-PickerScrollTop (viewport scrolling math)' {

    It 'does not scroll when the cursor is already visible' {
        Get-PickerScrollTop -Cursor 2 -ScrollTop 0 -ViewRows 10 -Count 45 | Should -Be 0
    }

    It 'scrolls down so a cursor below the window becomes visible' {
        # cursor 15, window of 10 -> top must be 6 (rows 6..15)
        Get-PickerScrollTop -Cursor 15 -ScrollTop 0 -ViewRows 10 -Count 45 | Should -Be 6
    }

    It 'scrolls up so a cursor above the window becomes visible' {
        Get-PickerScrollTop -Cursor 3 -ScrollTop 6 -ViewRows 10 -Count 45 | Should -Be 3
    }

    It 'clamps the window to the end of the list (no blank rows past the end)' {
        # last item, window of 10, 45 items -> top = 35 (rows 35..44)
        Get-PickerScrollTop -Cursor 44 -ScrollTop 0 -ViewRows 10 -Count 45 | Should -Be 35
    }

    It 'stays at 0 when every item fits in the window' {
        Get-PickerScrollTop -Cursor 2 -ScrollTop 0 -ViewRows 10 -Count 5 | Should -Be 0
    }

    It 'never returns a negative offset' {
        Get-PickerScrollTop -Cursor 0 -ScrollTop 0 -ViewRows 10 -Count 45 | Should -Be 0
    }
}

Describe 'Split-PickerDetail (picker detail line)' {

    It 'wraps at word boundaries within the width' {
        $r = @(Split-PickerDetail -Text 'Preview which log files are older than 90 days without deleting anything' -Width 40)
        $r.Count | Should -Be 2
        foreach ($line in $r) { $line.Length | Should -BeLessOrEqual 40 }
        $r[0] | Should -BeLike 'Preview which*'
    }

    It 'always returns exactly MaxLines, so the frame cannot jump' {
        # A variable-height detail block would move the status line every time
        # the cursor moved, which is why the height is fixed rather than fitted.
        (@(Split-PickerDetail -Text 'Short.' -Width 60)).Count       | Should -Be 2
        (@(Split-PickerDetail -Text '' -Width 60)).Count             | Should -Be 2
        (@(Split-PickerDetail -Text $null -Width 60)).Count          | Should -Be 2
        (@(Split-PickerDetail -Text 'a b c' -Width 60 -MaxLines 3)).Count | Should -Be 3
    }

    It 'leaves a note that fits completely unmarked' {
        $r = @(Split-PickerDetail -Text 'Actually delete them.' -Width 60)
        $r[0] | Should -Be 'Actually delete them.'
        $r[1] | Should -Be ''
    }

    It 'marks a clipped note so it cannot read as a complete one' {
        $r = @(Split-PickerDetail -Text ('word ' * 60) -Width 30)
        ($r -join '') | Should -BeLike "*$([char]0x2026)"
    }

    It 'terminates on a word longer than the width' {
        # Regression: the naive loop never shrinks the line in this case and
        # spins forever, which would hang the picker rather than fail it.
        $r = @(Split-PickerDetail -Text ('x' * 200) -Width 20)
        $r.Count | Should -Be 2
        $r[0].Length | Should -BeLessOrEqual 20
    }

    It 'is offered by the picker and used by how' {
        $picker = Get-Content -Raw -LiteralPath (Join-Path $commonDir 'Picker.ps1')
        $picker | Should -Match '\[scriptblock\] \$DetailRow'
        $how = Get-Content -Raw -LiteralPath (Join-Path $commonDir 'How.ps1')
        $how | Should -Match '-DetailRow'
    }
}

Describe 'Picker hotkeys (1-9 then a-z)' {

    It 'maps indices 0-8 to digits 1-9' {
        Get-PickerHotkey 0 | Should -Be '1'
        Get-PickerHotkey 8 | Should -Be '9'
    }

    It 'maps indices 9-34 to letters a-z' {
        Get-PickerHotkey 9  | Should -Be 'a'
        Get-PickerHotkey 34 | Should -Be 'z'
    }

    It 'returns empty past the addressable range' {
        Get-PickerHotkey 35 | Should -BeNullOrEmpty
        Get-PickerHotkey -1 | Should -BeNullOrEmpty
    }

    It 'parses digit and letter keys back to indices (case-insensitive)' {
        Get-PickerHotkeyIndex '1' | Should -Be 0
        Get-PickerHotkeyIndex '9' | Should -Be 8
        Get-PickerHotkeyIndex 'a' | Should -Be 9
        Get-PickerHotkeyIndex 'z' | Should -Be 34
        Get-PickerHotkeyIndex 'A' | Should -Be 9
    }

    It 'returns -1 for non-hotkey characters' {
        Get-PickerHotkeyIndex '0' | Should -Be -1
        Get-PickerHotkeyIndex '!' | Should -Be -1
    }

    It 'round-trips index -> key -> index for every addressable slot' {
        foreach ($i in 0..34) {
            Get-PickerHotkeyIndex ([char](Get-PickerHotkey $i)) | Should -Be $i
        }
    }
}

Describe 'Find-GitProject' {

    BeforeAll {
        $script:projRoot = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ("prj-ut-" + [Guid]::NewGuid().ToString('N')))).FullName
        # Two fake repos at different depths; each a .git dir with a HEAD on `main`.
        foreach ($r in 'alpha', 'org\beta') {
            $git = Join-Path (Join-Path $projRoot $r) '.git'
            New-Item -ItemType Directory -Path $git -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $git 'HEAD') -Value 'ref: refs/heads/main'
        }
        New-Item -ItemType Directory -Path (Join-Path $projRoot 'notarepo') -Force | Out-Null
        $script:Config.ProjectRoots = @($projRoot)
        $script:ProjectsCache = $null
    }
    AfterAll {
        $script:Config.ProjectRoots = @()
        $script:ProjectsCache = $null
        Remove-Item -LiteralPath $projRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'finds git repos at any depth under the root' {
        $found = @(Find-GitProject -Refresh)
        $found.Label | Should -Contain 'alpha'
        $found.Label | Should -Contain 'beta'
    }

    It 'reads the branch from .git/HEAD' {
        (@(Find-GitProject -Refresh) | Where-Object Label -EQ 'alpha').Branch | Should -Be 'main'
    }

    It 'ignores directories that are not repos' {
        (@(Find-GitProject -Refresh)).Label | Should -Not -Contain 'notarepo'
    }

    It 'caches the result until -Refresh' {
        $first = @(Find-GitProject -Refresh).Count
        # Add a repo, but a plain call should still return the cached list.
        $extra = Join-Path (Join-Path $projRoot 'gamma') '.git'
        New-Item -ItemType Directory -Path $extra -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $extra 'HEAD') -Value 'ref: refs/heads/main'
        @(Find-GitProject).Count        | Should -Be $first
        @(Find-GitProject -Refresh).Count | Should -Be ($first + 1)
    }
}

Describe 'Format-TaskResult (LastTaskResult decoding)' {
    It 'maps success to a clean word' {
        Format-TaskResult 0 | Should -Be 'Success'
    }
    It 'decodes the 0x4130x status family' {
        Format-TaskResult 267009 | Should -Be 'Currently running'   # 0x41301
        Format-TaskResult 267011 | Should -Be 'Has not yet run'     # 0x41303
    }
    It 'shows an unknown code as unsigned 32-bit hex (negative Int32 normalized)' {
        # 0x80070002 comes back from Get-ScheduledTaskInfo as the Int32 -2147024894.
        Format-TaskResult -2147024894 | Should -Be 'Exit code 0x80070002'
    }
    It "explains an exit code that is a Win32 error with Windows' own message" {
        # A script can exit with e.g. 1244 (ERROR_NOT_AUTHENTICATED) so that the result says
        # what went wrong. The wording follows the OS language, so only the shape is checked.
        Format-TaskResult 1244 | Should -Match '^\D.+ \(0x4DC\)$'
        Format-TaskResult 21 | Should -Match '^\D.+ \(0x15\)$'
    }
    It 'keeps hex for an exit code Windows has no message for' {
        Format-TaskResult 0xFFFE | Should -Be 'Exit code 0x0000FFFE'
    }
}

Describe 'Test-ToolkitTaskVisible (default scope excludes \Microsoft)' {
    It 'shows root-level and custom-folder tasks' {
        Test-ToolkitTaskVisible -TaskPath '\'         | Should -BeTrue
        Test-ToolkitTaskVisible -TaskPath '\MyJobs\'  | Should -BeTrue
    }
    It "hides Windows' own \Microsoft\* tasks by default" {
        Test-ToolkitTaskVisible -TaskPath '\Microsoft\Windows\Defrag\' | Should -BeFalse
    }
    It '-IncludeAll shows everything, including \Microsoft\*' {
        Test-ToolkitTaskVisible -TaskPath '\Microsoft\Windows\Defrag\' -IncludeAll | Should -BeTrue
    }
}

Describe 'Test-ArpEntryVisible (Programs and Features visibility rules)' {

    # A minimal entry that should pass every rule, cloned and spoiled per test.
    BeforeEach {
        $script:entry = [pscustomobject]@{
            DisplayName     = 'Contoso Widget'
            UninstallString = 'C:\Program Files\Contoso\uninst.exe'
        }
    }

    It 'shows an ordinary application' {
        Test-ArpEntryVisible -Entry $entry | Should -BeTrue
    }
    It 'hides a nameless key (install metadata, not an app)' {
        $entry.DisplayName = $null
        Test-ArpEntryVisible -Entry $entry | Should -BeFalse
    }
    It 'hides SystemComponent entries' {
        $entry | Add-Member SystemComponent 1
        Test-ArpEntryVisible -Entry $entry | Should -BeFalse
    }
    It 'hides child entries that nest under a parent product' {
        $entry | Add-Member ParentKeyName 'Office16'
        Test-ArpEntryVisible -Entry $entry | Should -BeFalse
    }
    It 'hides updates and hotfixes by ReleaseType' {
        foreach ($t in 'Security Update', 'Update Rollup', 'Hotfix', 'ServicePack') {
            $e = [pscustomobject]@{ DisplayName = 'KB123'; UninstallString = 'x.exe'; ReleaseType = $t }
            Test-ArpEntryVisible -Entry $e | Should -BeFalse -Because "$t is an update, not a product"
        }
    }
    It 'keeps an entry whose ReleaseType is a normal product value' {
        $entry | Add-Member ReleaseType 'Full'
        Test-ArpEntryVisible -Entry $entry | Should -BeTrue
    }
    It 'hides a stale record with no way to uninstall it' {
        $entry.UninstallString = $null
        Test-ArpEntryVisible -Entry $entry | Should -BeFalse
    }
    It 'accepts an entry that only has a quiet uninstall string' {
        $entry.UninstallString = $null
        $entry | Add-Member QuietUninstallString 'x.exe /S'
        Test-ArpEntryVisible -Entry $entry | Should -BeTrue
    }
    It '-IncludeHidden keeps everything except nameless keys' {
        $entry | Add-Member SystemComponent 1
        Test-ArpEntryVisible -Entry $entry -IncludeHidden | Should -BeTrue

        $nameless = [pscustomobject]@{ DisplayName = $null }
        Test-ArpEntryVisible -Entry $nameless -IncludeHidden | Should -BeFalse
    }
    It 'rejects a null entry rather than throwing' {
        Test-ArpEntryVisible -Entry $null | Should -BeFalse
    }
}

Describe 'Split-UninstallCommand (uninstall command-line parsing)' {

    # The unquoted-with-spaces case can only be resolved against a real
    # filesystem, so these tests build one: "<temp>/Program Files X/app.exe".
    BeforeAll {
        $script:appDir = Join-Path ([IO.Path]::GetTempPath()) ("uninst-ut-" + [Guid]::NewGuid().ToString('N'))
        $script:spaced = Join-Path $appDir 'Program Files X'
        New-Item -ItemType Directory -Path $spaced -Force | Out-Null
        $script:exePath = Join-Path $spaced 'uninstall.exe'
        Set-Content -LiteralPath $exePath -Value 'stub' -Encoding ascii
    }
    AfterAll {
        Remove-Item -LiteralPath $appDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'splits a quoted executable from its arguments' {
        $r = Split-UninstallCommand '"C:\Program Files\Git\unins000.exe" /SILENT'
        $r.FilePath  | Should -Be 'C:\Program Files\Git\unins000.exe'
        $r.Arguments | Should -Be '/SILENT'
    }
    It 'handles a quoted executable with no arguments' {
        $r = Split-UninstallCommand '"C:\Program Files\Mozilla Firefox\uninstall\helper.exe"'
        $r.FilePath  | Should -Be 'C:\Program Files\Mozilla Firefox\uninstall\helper.exe'
        $r.Arguments | Should -Be ''
    }
    It 'resolves an unquoted path containing spaces against the filesystem' {
        # The naive "split on the first space" answer would be "<temp>/Program".
        $r = Split-UninstallCommand $exePath
        $r.FilePath  | Should -Be $exePath
        $r.Arguments | Should -Be ''
    }
    It 'does not leak a path fragment into Arguments when the exe is the last token' {
        # Regression guard: $tokens[$n..($n-1)] counts DOWNWARD in PowerShell, so
        # the empty-tail case used to return the final path token as an argument
        # ("Files\WinRAR\uninstall.exe" for C:\Program Files\WinRAR\uninstall.exe).
        $r = Split-UninstallCommand $exePath
        $r.Arguments | Should -Not -Match 'Program|uninstall\.exe'
    }
    It 'keeps arguments after an unquoted path containing spaces' {
        $r = Split-UninstallCommand "$exePath /S --force"
        $r.FilePath  | Should -Be $exePath
        $r.Arguments | Should -Be '/S --force'
    }
    It 'treats a bare command name as PATH-resolved' {
        $r = Split-UninstallCommand 'MsiExec.exe /X{0DDC55F3-E24B-40CC-A90D-B1E89C5DB035}'
        $r.FilePath  | Should -Be 'MsiExec.exe'
        $r.Arguments | Should -Be '/X{0DDC55F3-E24B-40CC-A90D-B1E89C5DB035}'
    }
    It 'handles a multi-argument PATH command (the rundll32 driver form)' {
        $r = Split-UninstallCommand 'rundll32.exe setupapi,InstallHinfSection DefaultUninstall 132 C:\windows\INF\ZMBV.INF'
        $r.FilePath  | Should -Be 'rundll32.exe'
        $r.Arguments | Should -Be 'setupapi,InstallHinfSection DefaultUninstall 132 C:\windows\INF\ZMBV.INF'
    }
    It 'recovers from an unbalanced quote instead of throwing' {
        $r = Split-UninstallCommand '"C:\Tools\x.exe /S'
        $r.FilePath | Should -Not -BeNullOrEmpty
    }
    It 'returns nothing for empty or whitespace input' {
        Split-UninstallCommand ''    | Should -BeNullOrEmpty
        Split-UninstallCommand '   ' | Should -BeNullOrEmpty
        Split-UninstallCommand $null | Should -BeNullOrEmpty
    }
}

Describe 'Resolve-UninstallCommand (interactive vs unattended)' {

    BeforeAll {
        $script:msiApp = [pscustomobject]@{
            Name = 'ColorEngine'; ProductCode = '{0B48E952-494A-408B-8D9D-5F3331F96659}'
            UninstallString = 'MsiExec.exe /I{0B48E952-494A-408B-8D9D-5F3331F96659}'
            QuietUninstallString = $null
        }
        $script:quietApp = [pscustomobject]@{
            Name = 'CPU-Z'; ProductCode = $null
            UninstallString      = '"C:\Program Files\CPUID\CPU-Z\unins000.exe"'
            QuietUninstallString = '"C:\Program Files\CPUID\CPU-Z\unins000.exe" /SILENT'
        }
        $script:stubbornApp = [pscustomobject]@{
            Name = 'Mozilla Firefox'; ProductCode = $null
            UninstallString      = '"C:\Program Files\Mozilla Firefox\uninstall\helper.exe"'
            QuietUninstallString = $null
        }
    }

    It 'rewrites MSI /I to /x — /I opens the maintenance dialog, not an uninstall' {
        $r = Resolve-UninstallCommand -App $msiApp
        $r.Arguments | Should -BeLike '/x {0B48E952-*'
        $r.Arguments | Should -Not -Match '/I'
    }
    It 'synthesises a silent MSI removal even with no quiet string published' {
        $r = Resolve-UninstallCommand -App $msiApp -Silent
        $r.Silent    | Should -BeTrue
        $r.FilePath  | Should -Be 'msiexec.exe'
        $r.Arguments | Should -BeLike '/x {0B48E952-*/qn /norestart'
    }
    It 'prefers the publisher-supplied quiet command for -Silent' {
        $r = Resolve-UninstallCommand -App $quietApp -Silent
        $r.Silent    | Should -BeTrue
        $r.Arguments | Should -Be '/SILENT'
    }
    It 'uses the plain uninstall string when -Silent is not asked for' {
        $r = Resolve-UninstallCommand -App $quietApp
        $r.Silent    | Should -BeFalse
        $r.Arguments | Should -Be ''
    }
    It 'refuses to guess a silent switch, and explains why' {
        $r = Resolve-UninstallCommand -App $stubbornApp -Silent
        $r.FilePath | Should -BeNullOrEmpty
        $r.Reason   | Should -Match 'cannot be removed unattended'
        $r.Reason   | Should -Match 'Mozilla Firefox'
    }
    It 'reports a missing uninstall string rather than returning a broken command' {
        $r = Resolve-UninstallCommand -App ([pscustomobject]@{ Name = 'Ghost'; UninstallString = $null; ProductCode = $null })
        $r.FilePath | Should -BeNullOrEmpty
        $r.Reason   | Should -Match 'No UninstallString'
    }
}

Describe 'Get-InstalledApp (against the live registry)' {

    BeforeAll { $script:installed = @(Get-InstalledApp) }

    It 'finds applications on this machine' {
        $installed.Count | Should -BeGreaterThan 0
    }
    It 'never returns an entry without a name or a way to remove it' {
        foreach ($a in $installed) {
            $a.Name | Should -Not -BeNullOrEmpty
            ($a.UninstallString -or $a.QuietUninstallString) | Should -BeTrue -Because "$($a.Name) must be removable to be listed"
        }
    }
    It 'reports Silent only when a quiet command or a product code backs it' {
        foreach ($a in $installed | Where-Object Silent) {
            ($a.QuietUninstallString -or $a.ProductCode) | Should -BeTrue -Because "$($a.Name) claims Silent"
        }
    }
    It 'parses every product code as a GUID' {
        foreach ($a in $installed | Where-Object ProductCode) {
            $a.ProductCode | Should -Match '^\{[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\}$'
        }
    }
    It '-All is a superset of the default view' {
        @(Get-InstalledApp -All).Count | Should -BeGreaterOrEqual $installed.Count
    }
    It 'filters by name as a substring, case-insensitively' {
        $first = $installed[0].Name
        $frag  = $first.Substring(0, [Math]::Min(6, $first.Length)).ToLower()
        @(Get-InstalledApp -Name $frag).Name | Should -Contain $first
    }
    It 'returns nothing (without throwing) for a name that matches nothing' {
        @(Get-InstalledApp -Name 'zzz-no-such-app-zzz').Count | Should -Be 0
    }
    It 'does not throw on wildcard metacharacters in a plain name' {
        { Get-InstalledApp -Name 'C++ [x64]' } | Should -Not -Throw
    }
    It '-SilentOnly returns only unattended-capable apps' {
        foreach ($a in Get-InstalledApp -SilentOnly) { $a.Silent | Should -BeTrue }
    }
    It 'renders as a table by default, not a per-app list' {
        # A table has one header row; a list repeats "Name :" per object.
        $text = @($installed)[0..1] | Out-String -Width 250
        $text | Should -Match '(?m)^Name\s+Version\s+Publisher\s+Silent\s*$'
        $text | Should -Not -Match '(?m)^Name\s+:'
    }
}

Describe 'Get-OrCreateSecret (mocked vault)' {

    BeforeAll {
        # Stub the vault cmdlets so Pester has something to Mock — the real ones
        # live in Microsoft.PowerShell.SecretManagement, which this suite must
        # not require. [CmdletBinding()] is load-bearing: the code calls these
        # with -ErrorAction / -ErrorVariable, and common parameters only bind on
        # an advanced function. The param blocks must cover every argument the
        # code passes, since Pester builds each mock's binding from them.
        function Get-Secret          { [CmdletBinding()] param($Name, $Vault, [switch]$AsPlainText) throw "stub not mocked: Get-Secret $Name from $Vault (plain=$AsPlainText)" }
        function Set-Secret          { [CmdletBinding()] param($Name, $Secret, $Vault) throw "stub not mocked: Set-Secret $Name in $Vault ($Secret)" }
        function Get-SecretInfo      { [CmdletBinding()] param($Name, $Vault) throw "stub not mocked: Get-SecretInfo $Name in $Vault" }
        function Remove-Secret       { [CmdletBinding()] param($Name, $Vault) throw "stub not mocked: Remove-Secret $Name from $Vault" }
        function Get-SecretVault     { [CmdletBinding()] param($Name) throw "stub not mocked: Get-SecretVault $Name" }
        function Register-SecretVault { [CmdletBinding()] param($Name, $ModuleName, [switch]$DefaultVault) throw "stub not mocked: Register-SecretVault $Name ($ModuleName, default=$DefaultVault)" }
        function Unlock-SecretStore  { [CmdletBinding()] param() }

        # The four failure shapes, as measured against SecretManagement 1.1.2.
        # A missing SECRET and a missing VAULT both report category
        # ObjectNotFound and both messages contain "not found", so only the
        # error id separates them — that collision is the bug these guard.
        # Raised with Write-Error -ErrorRecord because that reproduces the real
        # cmdlet's "<id>,<command>" FullyQualifiedErrorId; a bare `throw $rec`
        # drops the suffix and would not exercise the same match.
        function New-VaultError ($Kind) {
            switch ($Kind) {
                'MissingSecret' { [System.Management.Automation.ErrorRecord]::new(
                        [System.Management.Automation.ItemNotFoundException]::new('The secret K was not found.'),
                        'GetSecretNotFound', 'ObjectNotFound', $null) }
                'MissingVault'  { [System.Management.Automation.ErrorRecord]::new(
                        [System.Management.Automation.PSInvalidOperationException]::new('Vault not found in registry: SecretStore'),
                        'GetSecretVaultNotFound', 'ObjectNotFound', $null) }
                'BrokenVault'   { [System.Management.Automation.ErrorRecord]::new(
                        [System.Management.Automation.PSInvalidOperationException]::new('Get-Secret function not found.'),
                        'GetSecretError', 'InvalidOperation', $null) }
                'Locked'        { [System.Management.Automation.ErrorRecord]::new(
                        [Exception]::new('A valid password is required to access the vault. Use the Unlock-SecretStore cmdlet.'),
                        'GetSecretError', 'InvalidOperation', $null) }
            }
        }
    }

    BeforeEach {
        $script:getCalls = 0
        Mock Get-SecretVault { [pscustomobject]@{ Name = 'SecretStore'; IsDefault = $true } }
        Mock Test-SecretStoreInteractive { $true }   # Pester runs with stdin redirected
        Mock Unlock-SecretStore { }
        Mock Set-Secret { }
        Mock Read-Host { ConvertTo-SecureString 'typed-at-prompt' -AsPlainText -Force }
    }

    It 'fetches vault-qualified, in a single call' {
        Mock Get-Secret { 'sk-value' }
        Get-OrCreateSecret -Name 'K' -AsPlainText | Should -Be 'sk-value'
        Should -Invoke Get-Secret -Times 1 -Exactly -ParameterFilter { $Name -eq 'K' -and $Vault -eq 'SecretStore' }
        Should -Invoke Read-Host -Times 0
    }

    It 'unlocks and retries once when the store is locked' {
        Mock Get-Secret {
            $script:getCalls++
            if ($script:getCalls -eq 1) { Write-Error -ErrorRecord (New-VaultError 'Locked') } else { 'sk-value' }
        }
        Get-OrCreateSecret -Name 'K' -AsPlainText | Should -Be 'sk-value'
        Should -Invoke Get-Secret -Times 2 -Exactly
        Should -Invoke Unlock-SecretStore -Times 1 -Exactly
    }

    It 'gives up after one unlock rather than looping on the prompt' {
        Mock Get-Secret { Write-Error -ErrorRecord (New-VaultError 'Locked') }
        Get-OrCreateSecret -Name 'K' -AsPlainText -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Should -Invoke Get-Secret -Times 2 -Exactly
        Should -Invoke Unlock-SecretStore -Times 1 -Exactly
        Should -Invoke Read-Host -Times 0
    }

    It 'prompts and stores when the secret is genuinely missing' {
        Mock Get-Secret { Write-Error -ErrorRecord (New-VaultError 'MissingSecret') }
        Get-OrCreateSecret -Name 'K' -AsPlainText | Should -Be 'typed-at-prompt'
        Should -Invoke Read-Host -Times 1 -Exactly
        Should -Invoke Set-Secret -Times 1 -Exactly -ParameterFilter { $Vault -eq 'SecretStore' }
    }

    It 'treats a missing vault as fatal and never prompts' {
        # Both this and the missing-secret case are ObjectNotFound with "not
        # found" in the message. Prompting here would take the value and lose it
        # on the equally broken Set-Secret.
        Mock Get-Secret { Write-Error -ErrorRecord (New-VaultError 'MissingVault') }
        $err = @()
        Get-OrCreateSecret -Name 'K' -AsPlainText -ErrorAction SilentlyContinue -ErrorVariable err | Should -BeNullOrEmpty
        Should -Invoke Read-Host -Times 0
        Should -Invoke Set-Secret -Times 0
        @($err | Where-Object { $_ -match 'Register-SecretVault' }).Count | Should -Be 1
    }

    It 'treats a broken vault extension as fatal despite "not found" in its message' {
        Mock Get-Secret { Write-Error -ErrorRecord (New-VaultError 'BrokenVault') }
        Get-OrCreateSecret -Name 'K' -AsPlainText -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Should -Invoke Read-Host -Times 0
        Should -Invoke Set-Secret -Times 0
    }

    It 'returns a stored empty value instead of re-prompting over it' {
        # An empty string is a real stored value; a truthiness gate reads it as
        # absent and the create path would overwrite the vault entry.
        Mock Get-Secret { '' }
        $r = Get-OrCreateSecret -Name 'K' -AsPlainText
        $r | Should -Be ''
        Should -Invoke Read-Host -Times 0
        Should -Invoke Set-Secret -Times 0
    }
}

Describe 'Get-StoredSecrets (mocked vault)' {

    BeforeAll {
        function Get-SecretInfo     { [CmdletBinding()] param($Name, $Vault) throw "stub not mocked: Get-SecretInfo $Name in $Vault" }
        function Unlock-SecretStore { [CmdletBinding()] param() }
        function New-ListError ($Message) {
            [System.Management.Automation.ErrorRecord]::new(
                [System.Management.Automation.PSInvalidOperationException]::new($Message),
                'GetSecretInfoError', 'InvalidOperation', $null)
        }
    }

    BeforeEach {
        $script:listCalls = 0
        Mock Test-SecretStoreInteractive { $true }
        Mock Unlock-SecretStore { }
    }

    It 'lists the vaults that answered and names the one that failed' {
        # The listing is unqualified (it reports VaultName per row), so one
        # broken vault must not blank the table for the healthy ones.
        Mock Get-SecretInfo {
            [pscustomobject]@{ Name = 'Anthropic-API-Key'; Type = 'SecureString'; VaultName = 'SecretStore' }
            Write-Error -ErrorRecord (New-ListError 'Vault OtherVault failed to load.')
        }
        $out = Get-StoredSecrets -WarningVariable w -WarningAction SilentlyContinue | Out-String
        $out          | Should -Match 'Anthropic-API-Key'
        ($w -join ' ') | Should -Match 'OtherVault'
    }

    It 'unlocks and retries once, then lists' {
        Mock Get-SecretInfo {
            $script:listCalls++
            if ($script:listCalls -eq 1) { Write-Error -ErrorRecord (New-ListError 'A valid password is required. Use the Unlock-SecretStore cmdlet.') }
            else { [pscustomobject]@{ Name = 'Anthropic-API-Key'; Type = 'SecureString'; VaultName = 'SecretStore' } }
        }
        $out = Get-StoredSecrets | Out-String
        $out | Should -Match 'Anthropic-API-Key'
        Should -Invoke Get-SecretInfo -Times 2 -Exactly
        Should -Invoke Unlock-SecretStore -Times 1 -Exactly
    }

    It 'distinguishes an empty vault from a broken one' {
        Mock Get-SecretInfo { }
        Get-StoredSecrets -WarningVariable w -WarningAction SilentlyContinue | Out-Null
        ($w -join ' ') | Should -Match 'not initialized'
    }

    It 'surfaces the real reason when the store is still locked after unlocking' {
        Mock Get-SecretInfo { Write-Error -ErrorRecord (New-ListError 'A valid password is required. Use the Unlock-SecretStore cmdlet.') }
        Get-StoredSecrets -WarningVariable w -WarningAction SilentlyContinue | Out-Null
        Should -Invoke Get-SecretInfo -Times 2 -Exactly
        ($w -join ' ') | Should -Match 'password'
    }
}

Describe 'Remove-StoredSecret (mocked vault)' {

    BeforeAll {
        function Remove-Secret      { [CmdletBinding()] param($Name, $Vault) throw "stub not mocked: Remove-Secret $Name from $Vault" }
        function Unlock-SecretStore { [CmdletBinding()] param() }
    }

    BeforeEach {
        $script:removeCalls = 0
        Mock Test-SecretStoreInteractive { $true }
        Mock Unlock-SecretStore { }
    }

    It 'deletes vault-qualified (-Vault is mandatory on Remove-Secret)' {
        Mock Remove-Secret { }
        Remove-StoredSecret -Name 'K'
        Should -Invoke Remove-Secret -Times 1 -Exactly -ParameterFilter { $Name -eq 'K' -and $Vault -eq 'SecretStore' }
    }

    It 'unlocks and retries once when the store is locked' {
        Mock Remove-Secret {
            $script:removeCalls++
            if ($script:removeCalls -eq 1) {
                Write-Error -ErrorRecord ([System.Management.Automation.ErrorRecord]::new(
                    [Exception]::new('A valid password is required. Use the Unlock-SecretStore cmdlet.'),
                    'RemoveSecretError', 'InvalidOperation', $null))
            }
        }
        Remove-StoredSecret -Name 'K'
        Should -Invoke Remove-Secret -Times 2 -Exactly
        Should -Invoke Unlock-SecretStore -Times 1 -Exactly
    }
}


Describe 'DownloadsOrganizer wrappers' {

    BeforeAll {
        # Read parameter names straight from the source with the AST, so this
        # needs neither the profile loaded nor the scripts executed.
        function script:Get-ParamName {
            param([string] $File, [string] $FunctionName)
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref] $null, [ref] $null)
            $block = if ($FunctionName) {
                $fn = $ast.Find({
                    param($n)
                    $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $FunctionName
                }, $true)
                if (-not $fn) { throw "function not found: $FunctionName in $File" }
                $fn.Body.ParamBlock
            } else { $ast.ParamBlock }
            @($block.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        }

        $script:aliasesFile = Join-Path $repoRoot 'Profiles/Common/Aliases.ps1'
        $script:organizer   = Join-Path $repoRoot 'DownloadsOrganizer'
    }

    # The wrappers exist so `toolkit` can read a .SYNOPSIS off the function AST
    # (an alias straight to the .ps1 would complete beautifully but vanish from
    # the catalog). The cost of that choice is a parameter list in two places,
    # so these tests are what stop the two copies drifting apart.
    It 'tagdl declares exactly the parameters of the script it forwards to' {
        $wrapper = Get-ParamName -File $script:aliasesFile -FunctionName 'Invoke-DownloadsTagger'
        $target  = Get-ParamName -File (Join-Path $script:organizer 'Invoke-DownloadsTag.ps1')
        $wrapper | Should -Be $target
    }

    It 'sortdl declares exactly the parameters of the script it forwards to' {
        $wrapper = Get-ParamName -File $script:aliasesFile -FunctionName 'Invoke-DownloadsSorter'
        $target  = Get-ParamName -File (Join-Path $script:organizer 'Invoke-DownloadsSort.ps1')
        $wrapper | Should -Be $target
    }

    It 'forwards only bound parameters, so the script keeps its own defaults' {
        # A default repeated in the wrapper is a second thing to drift; the
        # wrapper must splat $PSBoundParameters rather than pass every param.
        $src = Get-Content -Raw -LiteralPath $script:aliasesFile
        $src | Should -Match 'DownloadsTagScript @PSBoundParameters'
        $src | Should -Match 'DownloadsSortScript @PSBoundParameters'
        $wrapper = [System.Management.Automation.Language.Parser]::ParseFile(
            $script:aliasesFile, [ref] $null, [ref] $null).Find({
                param($n)
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $n.Name -eq 'Invoke-DownloadsTagger'
            }, $true)
        @($wrapper.Body.ParamBlock.Parameters | Where-Object { $_.DefaultValue }) | Should -BeNullOrEmpty
    }

    It 'keeps comment-based help reachable on every organizer script' {
        # A #Requires statement above the help block disqualifies it, and
        # Get-Help silently falls back to auto-generated syntax — which reads
        # as "<name>.ps1 [[-Path] <string>] ..." rather than the synopsis.
        foreach ($name in 'Invoke-DownloadsTag', 'Invoke-DownloadsSort', 'Get-DirDescriptions') {
            $file = Join-Path $script:organizer "$name.ps1"
            $synopsis = (Get-Help $file -ErrorAction SilentlyContinue).Synopsis
            $synopsis | Should -Not -BeNullOrEmpty -Because "$name should expose comment-based help"
            $synopsis | Should -Not -BeLike "$name*" -Because "$name fell back to generated syntax; move #Requires below the help block"
        }
    }
}


Describe 'how (mocked Claude API)' {

    BeforeAll {
        # A realistic Opus 5 response: thinking is on by default, so the answer
        # is NOT content[0] — that ordering is the regression this guards.
        $script:okResponse = {
            [pscustomobject]@{
                stop_reason = 'end_turn'
                content     = @(
                    [pscustomobject]@{ type = 'thinking'; thinking = '' }
                    [pscustomobject]@{ type = 'text'; text = (@{
                        candidates = @(
                            @{ command = 'Get-ChildItem -Recurse'; explanation = 'Everything below here.' }
                            @{ command = 'dird -Newest';           explanation = 'With descriptions.' }
                        )
                    } | ConvertTo-Json -Depth 10) }
                )
            }
        }
    }

    It 'reads the answer past the thinking block' {
        Mock Invoke-RestMethod $script:okResponse
        $c = @(Get-HowCandidate -Question 'q' -ApiKey 'k')
        $c.Count            | Should -Be 2
        $c[0].command       | Should -Be 'Get-ChildItem -Recurse'
        $c[1].explanation   | Should -Be 'With descriptions.'
    }

    It 'asks for structured output so the picker has something to render' {
        # Free text would put the model's formatting choices on this command's
        # critical path; the schema is what makes the candidates addressable.
        $script:body = $null
        Mock Invoke-RestMethod { $script:body = $Body | ConvertFrom-Json; & $script:okResponse }
        $null = Get-HowCandidate -Question 'q' -ApiKey 'k'
        $script:body.output_config.format.type      | Should -Be 'json_schema'
        $script:body.output_config.format.schema.required | Should -Be @('candidates')
        $script:body.output_config.format.schema.properties.candidates.items.required |
            Should -Be @('command', 'explanation')
    }

    It 'falls back to the shipped model when config names none, and yields to -Model' {
        # config.psd1's HowModel picks the default per machine; with no config
        # loaded (as here) the shipped choice stands. Sonnet is that choice on
        # measured grounds - see the model note at the top of How.ps1.
        $script:body = $null
        Mock Invoke-RestMethod { $script:body = $Body | ConvertFrom-Json; & $script:okResponse }
        $null = Get-HowCandidate -Question 'q' -ApiKey 'k'
        $script:body.model | Should -Be 'claude-sonnet-5'
        $null = Get-HowCandidate -Question 'q' -ApiKey 'k' -Model 'claude-opus-5'
        $script:body.model | Should -Be 'claude-opus-5'
    }

    It 'asks for three candidates by default' {
        # Measured: past rank two roughly half of what comes back restates
        # something above it, so the extra rows buy latency, not options.
        $script:HowCount | Should -Be 3
        $script:body = $null
        Mock Invoke-RestMethod { $script:body = $Body | ConvertFrom-Json; & $script:okResponse }
        $null = Get-HowCandidate -Question 'q' -ApiKey 'k'
        $script:body.system[0].text | Should -BeLike '*at most 3 candidates*'
    }

    It 'gives the model each toolkit command with its real parameters' {
        # The catalog used to carry names and synopses only, which told the
        # model a command existed while saying nothing about its surface - so
        # it invented plausible switches (`dird -Recurse`, `task -New`). The
        # parameters come from the live function, so they cannot drift.
        $line = Format-HowCatalogEntry -Entry ([pscustomobject]@{
            Command = 'how'; Function = 'how'; Synopsis = 'Ask Claude how to do something.' })
        $line | Should -BeLike '*-Question*'
        $line | Should -BeLike '*-NoToolkit*'
        $line | Should -BeLike '*Ask Claude how to do something.*'
        # Common parameters would be noise in every single line.
        $line | Should -Not -BeLike '*-ErrorAction*'
        $line | Should -Not -BeLike '*-Verbose*'
    }

    It 'still renders a catalog line for a command it cannot resolve' {
        $line = Format-HowCatalogEntry -Entry ([pscustomobject]@{
            Command = 'nope'; Function = 'No-SuchCommandAnywhere'; Synopsis = 'Does a thing.' })
        $line | Should -BeLike '*nope*'
        $line | Should -BeLike '*Does a thing.*'
    }

    It 'sends the toolkit catalog by default and drops it under -NoToolkit' {
        # The catalog is the difference between answering `prj` and answering
        # Set-Location, and it carries a cache breakpoint because it never varies.
        # Discovery itself is Describe 'Get-ToolkitCommand's job; this mocks it
        # so the assertion is about the wiring and nothing else.
        $script:body = $null
        Mock Get-ToolkitCommand { @([pscustomobject]@{ Command = 'prj'; Synopsis = 'Jump to a git repository.' }) }
        Mock Invoke-RestMethod { $script:body = $Body | ConvertFrom-Json; & $script:okResponse }

        $null = Get-HowCandidate -Question 'q' -ApiKey 'k'
        $withCatalog = $script:body.system[0].text
        $withCatalog | Should -BeLike '*prj -*Jump to a git repository.*'
        $script:body.system[0].cache_control.type | Should -Be 'ephemeral'

        $null = Get-HowCandidate -Question 'q' -ApiKey 'k' -NoToolkit
        $script:body.system[0].text.Length | Should -BeLessThan $withCatalog.Length
        $script:body.system[0].text | Should -Not -BeLike '*prj -*'
    }

    It 'still answers when the catalog is unavailable' {
        # A broken catalog must cost context, not the whole command.
        $script:body = $null
        Mock Get-ToolkitCommand { throw 'catalog exploded' }
        Mock Invoke-RestMethod { $script:body = $Body | ConvertFrom-Json; & $script:okResponse }
        { Get-HowCandidate -Question 'q' -ApiKey 'k' } | Should -Not -Throw
        $script:body.system[0].text | Should -Not -BeNullOrEmpty
    }

    It 'surfaces a safety refusal instead of parsing empty content' {
        # A refusal is HTTP 200 with stop_reason 'refusal', so the status code
        # never reveals it and content[] may be empty.
        Mock Invoke-RestMethod { [pscustomobject]@{ stop_reason = 'refusal'; content = @() } }
        { Get-HowCandidate -Question 'q' -ApiKey 'k' } | Should -Throw '*declined*'
    }

    It 'reports a response that carries no text block' {
        Mock Invoke-RestMethod { [pscustomobject]@{ stop_reason = 'end_turn'; content = @(
            [pscustomobject]@{ type = 'thinking'; thinking = '' }) } }
        { Get-HowCandidate -Question 'q' -ApiKey 'k' } | Should -Throw '*no text content*'
    }

    It 'drops a candidate with no command rather than rendering a blank row' {
        Mock Invoke-RestMethod { [pscustomobject]@{ stop_reason = 'end_turn'; content = @(
            [pscustomobject]@{ type = 'text'; text = (@{ candidates = @(
                @{ command = ''; explanation = 'empty' }
                @{ command = 'ls'; explanation = 'real' }) } | ConvertTo-Json -Depth 10) }) } }
        $c = @(Get-HowCandidate -Question 'q' -ApiKey 'k')
        $c.Count      | Should -Be 1
        $c[0].command | Should -Be 'ls'
    }

    It 'hands the command back without throwing in a host with no buffer' {
        Mock Set-Clipboard { }
        { Out-HowCommand -Command 'Get-Date' } | Should -Not -Throw
    }

    It 'never writes to the input buffer from the command path' {
        # The regression this pins: PSConsoleReadLine::Insert() does NOT throw
        # when called from a normal command — the line has already been
        # submitted, so it appends the command to the echo of what the user
        # typed and leaves the display mangled. Buffer edits are only safe
        # inside the key handler, where the buffer is still live.
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $commonDir 'How.ps1'), [ref] $null, [ref] $null)
        foreach ($name in 'Out-HowCommand', 'how', 'Get-HowCommand') {
            $fn = $ast.Find({
                param($n)
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name
            }, $true)
            $fn | Should -Not -BeNullOrEmpty -Because "$name should exist"
            $fn.Extent.Text | Should -Not -Match '::(Insert|Replace)\(' -Because "$name must not edit the input buffer"
        }
    }

    It 'binds the chord that can reach the buffer' {
        # The counterpart to the rule above: the buffer edit has to live
        # somewhere, and that somewhere is the key handler.
        $src = Get-Content -Raw -LiteralPath (Join-Path $commonDir 'How.ps1')
        $src | Should -Match 'Set-PSReadLineKeyHandler'
        $src | Should -Match '::Replace\('
    }

    It 'leaves PSReadLine alone when output is redirected' {
        # No line editor to bind to, and finding out used to import PSReadLine:
        # the load-time cost the smoke suite's 40% share check kept tripping on.
        $how = Join-Path $commonDir 'How.ps1'
        & pwsh -NoProfile -NoLogo -NonInteractive -Command ". '$how'; [bool](Get-Module PSReadLine)" | Should -Be 'False'
    }

    It 'returns the command the picker selected' {
        Mock Get-HowApiKey { 'sk-test' }
        Mock Get-HowCandidate { @([pscustomobject]@{ command = 'Get-Date'; explanation = 'now' }) }
        Mock Show-Picker { [pscustomobject]@{ command = 'Get-Date'; explanation = 'now' } }
        Get-HowCommand -Question 'q' -Quiet | Should -Be 'Get-Date'
    }

    It 'returns nothing when the picker is cancelled' {
        Mock Get-HowApiKey { 'sk-test' }
        Mock Get-HowCandidate { @([pscustomobject]@{ command = 'Get-Date'; explanation = 'now' }) }
        Mock Show-Picker { $null }
        Get-HowCommand -Question 'q' -Quiet | Should -BeNullOrEmpty
    }

    It 'stays silent under -Quiet when the call fails' {
        # The chord runs with the prompt line still on screen; anything written
        # over it leaves artifacts, so the quiet path must swallow its own UX.
        Mock Get-HowApiKey { 'sk-test' }
        Mock Get-HowCandidate { throw 'boom' }
        $out = Get-HowCommand -Question 'q' -Quiet 6>&1
        $out | Should -BeNullOrEmpty
    }

    It 'stands down from the effort parameter for a model that rejects it' {
        # Haiku 4.5 answers output_config.effort with a 400, which made -Model
        # fail on the cheapest model anyone would reach for. An allow-list of
        # which models accept it goes stale every release, so the request asks
        # once and retries without it when the API says no.
        $script:calls = 0
        $script:bodies = @()
        Mock Invoke-RestMethod {
            $script:calls++
            $script:bodies += ($Body | ConvertFrom-Json)
            if ($script:calls -eq 1) {
                $rec = [System.Management.Automation.ErrorRecord]::new(
                    [Exception]::new('400 Bad Request'), 'x', 'InvalidOperation', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                    '{"error":{"message":"This model does not support the effort parameter."}}')
                throw $rec
            }
            & $script:okResponse
        }

        $c = @(Get-HowCandidate -Question 'q' -ApiKey 'k' -Model 'claude-haiku-4-5')
        $script:calls | Should -Be 2
        $script:bodies[0].output_config.effort | Should -Not -BeNullOrEmpty
        $script:bodies[1].output_config.PSObject.Properties.Name | Should -Not -Contain 'effort'
        $script:bodies[1].output_config.format.type | Should -Be 'json_schema'
        $c.Count | Should -Be 2
    }

    It 'does not retry a failure that has nothing to do with effort' {
        $script:calls = 0
        Mock Invoke-RestMethod { $script:calls++; throw 'overloaded_error' }
        { Get-HowCandidate -Question 'q' -ApiKey 'k' } | Should -Throw
        $script:calls | Should -Be 1
    }

    It 'keeps every row inside the width it is given' {
        # Show-Picker renders any row that overflows the window as stripped
        # plain text, because truncating mid-escape would leak a broken
        # sequence into the frame. An unclamped long command therefore came out
        # white and note-less among cyan neighbours - the row has to fit for
        # the colour to survive.
        $long = [pscustomobject]@{ command = ('Get-ChildItem ' + ('x' * 400)); explanation = 'Very long.' }
        $cyan = [regex]::Escape(([char]27) + '[36m')
        foreach ($w in 40, 80, 120, 200) {
            $row = Format-HowRow -Item $long -Width $w
            (Get-PickerPlainText $row).Length | Should -BeLessOrEqual $w
            $row | Should -Match $cyan
        }
    }

    It 'puts the whole command in the detail line when the row had to clip it' {
        # At narrow widths two candidates can render as identical rows, with the
        # part that differs (-WhatIf vs -Force) past the cut. Leading the detail
        # with the command means the choice is made on what will run.
        $item = [pscustomobject]@{
            command     = 'Get-ChildItem -Recurse | Remove-Item -Force ' + ('#' * 80)
            explanation = 'Deletes them.'
        }
        $d = Format-HowDetail -Item $item -RowWidth 60
        $d | Should -BeLike '*Remove-Item -Force*'
        $d | Should -BeLike '*Deletes them.*'
    }

    It 'leaves the command out of the detail when it already fits its row' {
        $item = [pscustomobject]@{ command = 'ls'; explanation = 'List the folder.' }
        Format-HowDetail -Item $item -RowWidth 60 | Should -Be 'List the folder.'
    }

    It 'falls back to the command alone when a candidate has no note' {
        $item = [pscustomobject]@{ command = ('x' * 80); explanation = '' }
        Format-HowDetail -Item $item -RowWidth 20 | Should -Be ('x' * 80)
    }

    It 'gives the whole row to the command when the note has no room' {
        $row = Format-HowRow -Item ([pscustomobject]@{ command = ('a' * 100); explanation = 'notetext' }) -Width 60
        Get-PickerPlainText $row | Should -Not -Match 'notetext'
    }

    It 'shows both columns when there is room' {
        $row = Format-HowRow -Item ([pscustomobject]@{ command = 'ls'; explanation = 'notetext' }) -Width 60
        Get-PickerPlainText $row | Should -Match 'notetext'
    }

    It 'is discoverable through the catalog' {
        # Get-ToolkitCommand reads the toolkit's source files, so point it at
        # the repo the same way Describe 'Get-ToolkitCommand' does.
        $saved = $script:ProfileRoot
        $script:ProfileRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'Profiles'
        try {
            $entry = Get-ToolkitCommand | Where-Object Command -EQ 'how'
            $entry          | Should -Not -BeNullOrEmpty
            $entry.Group    | Should -Be 'How-to lookup'
            $entry.Synopsis | Should -Not -BeNullOrEmpty
        }
        finally { $script:ProfileRoot = $saved }
    }
}
