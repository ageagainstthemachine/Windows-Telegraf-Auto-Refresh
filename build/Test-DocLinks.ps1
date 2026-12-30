#Checks that the links between the Markdown pages work: that the files exist, and the headings that links point to.
#It works offline. Of the links to websites, it only checks those to files on the main branch of this repository.
param (
    #A folder, or a zip file made by Build-Release.ps1. In a zip file, relative links must lead to files that are in it.
    [string] $Path = (Split-Path -Parent $PSScriptRoot)
)
$ErrorActionPreference = 'Stop'
$repository = 'https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/(?:blob|tree)/main/'

#Removes what GitHub shows as it is written, where a link isn't a link and a heading isn't a heading. Lines stay lines.
function Get-PageText([string] $File, [switch] $KeepCode)
{
    $fence = ''
    $lines = foreach ($line in [IO.File]::ReadAllLines($File))
    {
        if ($fence)
        {
            if ($line -match "^\s*$fence+\s*$") { $fence = '' }
            ''
        }
        elseif ($line -match '^\s*(`{3,}|~{3,})') { $fence = $Matches[1]; '' }
        else { $line }
    }
    $blank = { "`n" * ($args[0].Value.Split("`n").Count - 1) }
    $text = [regex]::Replace(($lines -join "`n"), '(?s)<!--.*?-->', $blank)
    if (-not $KeepCode) { $text = [regex]::Replace($text, '(?s)(?<!`)(`+)(?!`)((?!\n\n).)+?(?<!`)\1(?!`)', $blank) }
    return $text
}

#The names that GitHub gives to the headings of a page, and names set with <a id="...">
function Get-Anchor([string] $File)
{
    $seen = @{}
    $text = Get-PageText $File -KeepCode
    foreach ($match in [regex]::Matches($text, '(?m)^ {0,3}#{1,6}[ \t]+(.+?)[ \t]*#*[ \t]*$'))
    {
        #Of a link, only the text counts
        $name = [regex]::Replace($match.Groups[1].Value, '!?\[([^\]]*)\]\([^)]*\)', '$1')
        $name = [regex]::Replace($name.ToLowerInvariant(), '[^\p{L}\p{M}\p{N}\p{Pc} -]', '').Replace(' ', '-')
        #A heading that is there twice gets a number
        $unique = $name
        for ($number = 1; $seen.ContainsKey($unique); $number++) { $unique = "$name-$number" }
        $seen[$unique] = $true
        $unique
    }
    [regex]::Matches($text, '<a\s[^>]*?\b(?:id|name)="([^"]+)"') | ForEach-Object { $_.Groups[1].Value }
}

$extracted = $null
try
{
    $root = (Resolve-Path -LiteralPath $Path).ProviderPath
    $isZip = Test-Path -LiteralPath $root -PathType Leaf
    if ($isZip)
    {
        $extracted = Join-Path ([IO.Path]::GetTempPath()) "doc-links-$([guid]::NewGuid())"
        Expand-Archive -LiteralPath $root -DestinationPath $extracted
        $folders = @(Get-ChildItem -LiteralPath $extracted)
        if ($folders.Count -ne 1) { throw 'The zip file must contain a single folder.' }
        $root = $folders[0].FullName
    }
    $root = (Get-Item -LiteralPath $root -Force).FullName.TrimEnd('\', '/')

    #The names exactly as they are, because GitHub tells capital letters from small ones, and Windows doesn't
    $names = New-Object Collections.Generic.HashSet[string]
    $pages = @()
    foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -Force)
    {
        $name = $item.FullName.Substring($root.Length + 1).Replace('\', '/')
        if ($name -match '^(\.git|dist)(/|$)') { continue }
        $null = $names.Add($name)
        if (-not $item.PSIsContainer -and $name -like '*.md') { $pages += $name }
    }
    if (-not $pages) { throw "There are no Markdown pages in $Path." }

    $anchors = @{}
    foreach ($page in $pages) { $anchors[$page] = @(Get-Anchor (Join-Path $root $page)) }

    $count = 0
    $problems = @()
    foreach ($page in $pages)
    {
        $text = Get-PageText (Join-Path $root $page)
        #[text](target), [name]: target, and HTML
        $links = [regex]::Matches($text, '\]\(\s*(?:<(?<to>[^>\n]*)>|(?<to>[^\s)]+))|(?m:^ {0,3}\[[^\]\n]+\]:\s*<?(?<to>[^\s>]+))|\b(?:href|src)="(?<to>[^"]+)"')
        foreach ($link in $links)
        {
            $target = $link.Groups['to'].Value
            $line = $text.Substring(0, $link.Index).Split("`n").Count
            $folder = if ($page.Contains('/')) { $page.Substring(0, $page.LastIndexOf('/')) } else { '' }
            if ($target -match "^$repository")
            {
                #The zip file doesn't have all of the repository
                if ($isZip) { continue }
                $target = $target -replace "^$repository"
                $folder = ''
            }
            elseif ($target -match '^([a-z][a-z0-9+.-]*:|//)') { continue }
            $count++

            $file, $anchor = $target.Split('#', 2)
            $file = [Uri]::UnescapeDataString($file.Split('?')[0])
            $problem = $null
            if ($file.StartsWith('/')) { $problem = 'starts with a slash' }
            elseif ($file)
            {
                #Puts the folder and the link together, and resolves "." and ".."
                $parts = New-Object Collections.Generic.List[string]
                foreach ($part in "$folder/$file".Split('/'))
                {
                    if ($part -in '', '.') { continue }
                    if ($part -ne '..') { $parts.Add($part) }
                    elseif ($parts.Count) { $parts.RemoveAt($parts.Count - 1) }
                    else { $problem = 'leads out of the folder' }
                }
                $file = $parts -join '/'
                if (-not $problem -and $file -and -not $names.Contains($file)) { $problem = 'file not found' }
            }
            else { $file = $page }
            if (-not $problem -and $anchor -and $anchors.ContainsKey($file) -and $anchors[$file] -cnotcontains [Uri]::UnescapeDataString($anchor))
            {
                $problem = 'heading not found'
            }
            if ($problem) { $problems += "${page}:$line  $($link.Groups['to'].Value)  ($problem)" }
        }
    }
    if ($problems)
    {
        $problems | Write-Host
        throw "$($problems.Count) link(s) don't work."
    }
    Write-Host "Checked $count links in $($pages.Count) pages of $(Split-Path -Leaf $Path): all work."
}
finally { if ($extracted -and (Test-Path -LiteralPath $extracted)) { Remove-Item -LiteralPath $extracted -Recurse -Force } }
