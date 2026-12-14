<#
.SYNOPSIS
  Creates an ERP module, ModularBlazor.Module.ERP.<Name>, from the Clean Architecture template.

.DESCRIPTION
  Runs platform-module-ca from this checkout (in a private template hive, so your installed templates are not touched)
  and renames the result to the ERP naming:

    projects, assemblies, namespaces  ModularBlazor.Module.ERP.<Name>.{Core,UseCases,Infrastructure,Web,Client,Admin}
    module id, routes, permissions    erp-<name>            (erp-finance, /api/erp-finance, erp-finance.read)
    database schema and table prefix  erp_<name>
    events                            erp-<name>.<event>.v1

  <Name>.Admin is the Blazor client module (the template's Module.<Name>).

  Two things are added that ERP modules need: Core references ModularBlazor.Module.ERP.BuildingBlocks (money, document
  numbers, posting messages) from the soft-square-net feed, and the integration tests also run on a real PostgreSQL in
  a container (scripts/erp; they need Docker).

.EXAMPLE
  ./scripts/New-ErpModule.ps1 -Name Finance -Output ../ModularBlazor.Module.ERP.Finance
#>
[CmdletBinding()]
param(
    # PascalCase: Finance, MasterData, HR, BuildingBlocks.
    [Parameter(Mandatory)] [ValidatePattern('^[A-Z][A-Za-z0-9]{1,30}$', Options = 'None')] [string] $Name,
    # Defaults to ./ModularBlazor.Module.ERP.<Name>. Must be empty or not exist.
    [string] $Output
)

$ErrorActionPreference = 'Stop'

$full = "ModularBlazor.Module.ERP.$Name"
$id = "erp-$($Name.ToLowerInvariant())"
$schema = "erp_$($Name.ToLowerInvariant())"
if (-not $Output) { $Output = Join-Path (Get-Location) $full }
$Output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
if ((Test-Path $Output) -and (Get-ChildItem -Force $Output)) { throw "The output folder is not empty: $Output" }

$buildingBlocksVersion = '0.1.0'
$testcontainersVersion = '4.17.0'

# A name the template cannot produce by itself, so every occurrence in its output is the module's name.
$mark = 'Zzerpzz'
$lower = $mark.ToLowerInvariant()

$template = Join-Path $PSScriptRoot '../templates/ModuleTemplate.CleanArchitecture'
$work = Join-Path ([IO.Path]::GetTempPath()) "erp-module-$([Guid]::NewGuid().ToString('N'))"
$raw = Join-Path $work 'raw'
try {
    dotnet new install $template --debug:custom-hive (Join-Path $work 'hive') | Out-Null
    if ($LASTEXITCODE) { throw "dotnet new install failed ($LASTEXITCODE)." }
    dotnet new platform-module-ca -n $mark -o $raw --debug:custom-hive (Join-Path $work 'hive') | Out-Null
    if ($LASTEXITCODE) { throw "dotnet new failed ($LASTEXITCODE)." }

    # Ordered, case-sensitive: the longer forms first. Used for both paths and file contents.
    $renames = @(
        @("<workspace>/Module.$mark", "<workspace>/$full"),
        @("soft.square.net.WebApi.Modules.$mark", $full),
        @("soft.square.net.Module.$mark", "$full.Admin"),
        @("ModularBlazor.Module.$mark", $full),
        @("WebApi.Modules.$mark", $full),
        @("Module.$mark.Tests", "$full.Admin.Tests"),
        @("Module.$mark", "$full.Admin"),
        @($mark, $Name)
    )

    function Rename-Text([string] $text) {
        foreach ($pair in $renames) { $text = $text.Replace($pair[0], $pair[1]) }
        return $text
    }

    foreach ($file in Get-ChildItem -Path $raw -Recurse -File -Force) {
        $relative = $file.FullName.Substring((Resolve-Path $raw).ProviderPath.Length + 1).Replace('\', '/')
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $text = [IO.File]::ReadAllText($file.FullName)

        # In the data layer the lowercase name is the schema, except where it is the source of integration events.
        if ($relative -like "*.Infrastructure/*.cs") {
            $text = $text.Replace("${lower}_", "${schema}_")
            $text = [regex]::Replace($text, "(?m)^(?!.*\bSource = ).*`"$lower`".*$", { param($line) $line.Value.Replace("`"$lower`"", "`"$schema`"") })
        }
        $text = $text.Replace("schema `"$lower`"", "schema `"$schema`"")
        $text = Rename-Text $text
        $text = $text.Replace($lower, $id)

        # Assemblies and root namespaces are the project names, without the platform's soft.square.net prefix.
        if ($relative -eq 'Directory.Build.props') {
            $text = $text.Replace('$(SoftSquarePrefix).$(MSBuildProjectName)', '$(MSBuildProjectName)')
            $text = $text.Replace("The platform's naming: every assembly and root namespace is prefixed.",
                'ERP modules: assemblies and namespaces are the project names, ModularBlazor.Module.ERP.<Name>.<Layer>.')
        }
        if ($relative -like '*Playground.csproj') {
            $text = $text.Replace("soft.square.net.$full", $full)
        }

        $target = Join-Path $Output ((Rename-Text $relative).Replace($lower, $id))
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        [IO.File]::WriteAllText($target, $text, [Text.UTF8Encoding]::new($bom))
    }

    # Adds text after an anchor in a generated file; a template that no longer has the anchor fails here, not later.
    function Add-After([string] $relative, [string] $anchor, [string] $addition) {
        $path = Join-Path $Output $relative
        $text = [IO.File]::ReadAllText($path)
        $at = $text.IndexOf($anchor, [StringComparison]::Ordinal)
        if ($at -lt 0) { throw "'$anchor' is not in $relative any more: update New-ErpModule.ps1." }
        $newline = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
        [IO.File]::WriteAllText($path, $text.Insert($at + $anchor.Length, $newline + $addition.Replace("`n", $newline)))
    }

    $blocks = 'ModularBlazor.Module.ERP.BuildingBlocks'
    Add-After 'NuGet.Config' '<package pattern="soft.square.net.*" />' '      <package pattern="ModularBlazor.Module.ERP.*" />'
    Add-After "src/$full.Core/$full.Core.csproj" "</PropertyGroup>" @"

  <ItemGroup>
    <!-- Money, document numbers and the messages to Finance. The module ships its own copy. -->
    <PackageReference Include="$blocks" Version="$buildingBlocksVersion" />
  </ItemGroup>
"@.Replace("`r`n", "`n")

    $tests = "tests/$full.IntegrationTests"
    Add-After "$tests/$full.IntegrationTests.csproj" '<PackageReference Include="soft.square.net.WebApi.Data" Version="$(ModularBlazorPlatformVersion)" />' "    <PackageReference Include=`"Testcontainers.PostgreSql`" Version=`"$testcontainersVersion`" />"
    foreach ($file in Get-ChildItem (Join-Path $PSScriptRoot 'erp/tests/IntegrationTests/Data') -File) {
        $text = [IO.File]::ReadAllText($file.FullName).Replace('ModuleName', $Name)
        [IO.File]::WriteAllText((Join-Path $Output "$tests/Data/$($file.Name)"), $text, [Text.UTF8Encoding]::new($false))
    }
}
finally {
    if (Test-Path $work) { Remove-Item -Recurse -Force $work }
}

Write-Host "Created $full (module id $id, schema $schema) in $Output"
