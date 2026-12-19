BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:sqliteDocumentationModule = Import-QuietTestLibrary -Name SqliteDocumentation
}

Describe 'New-QuietSqliteDocumentationAdapter' {
    It 'compiles and loads the adapter type from source without Add-Type reference discovery' {
        $namespace = "QuietCliDocumentation.Tests_$([guid]::NewGuid().ToString('N'))"
        $source = 'namespace FrenchExDev2.QuietCli.Storage { public sealed class Database {} }'
        $adapter = & $script:sqliteDocumentationModule {
            param($adapterSource, $adapterNamespace)
            New-QuietSqliteDocumentationAdapter -Source $adapterSource -AdapterNamespace $adapterNamespace
        } $source $namespace
        $adapter.FullName | Should -BeExactly "$namespace.Database"
        $adapter.Assembly.GetName().Name | Should -Match '\AQuietCliDocumentationAdapter_[0-9a-f]{32}\z'
    }

    It 'reports every compiler error on its own line' {
        $namespace = "QuietCliDocumentation.Tests_$([guid]::NewGuid().ToString('N'))"
        $source = 'namespace FrenchExDev2.QuietCli.Storage { public sealed class Database { int first = "a"; int second = "b"; } }'
        {
            & $script:sqliteDocumentationModule {
                param($adapterSource, $adapterNamespace)
                New-QuietSqliteDocumentationAdapter -Source $adapterSource -AdapterNamespace $adapterNamespace
            } $source $namespace
        } | Should -Throw -ExpectedMessage ('SqliteDocumentationAdapterCompilationFailed:*error CS0029*' + [Environment]::NewLine + '*error CS0029*')
    }

    It 'reports compiler diagnostics when the C# source is invalid' {
        $namespace = "QuietCliDocumentation.Tests_$([guid]::NewGuid().ToString('N'))"
        $source = 'namespace FrenchExDev2.QuietCli.Storage { public sealed class Database { }'
        {
            & $script:sqliteDocumentationModule {
                param($adapterSource, $adapterNamespace)
                New-QuietSqliteDocumentationAdapter -Source $adapterSource -AdapterNamespace $adapterNamespace
            } $source $namespace
        } | Should -Throw -ExpectedMessage 'SqliteDocumentationAdapterCompilationFailed:*error CS*'
    }

    It 'reports when the compiled source does not define the adapter type' {
        $namespace = "QuietCliDocumentation.Tests_$([guid]::NewGuid().ToString('N'))"
        $source = 'namespace FrenchExDev2.QuietCli.Storage { public sealed class Other {} }'
        {
            & $script:sqliteDocumentationModule {
                param($adapterSource, $adapterNamespace)
                New-QuietSqliteDocumentationAdapter -Source $adapterSource -AdapterNamespace $adapterNamespace
            } $source $namespace
        } | Should -Throw -ExpectedMessage 'SqliteDocumentationAdapterMissing:*'
    }
}

Describe 'Get-QuietSqliteSourceStatement' {
    It 'preserves SQL value text, source lines, and statement kinds' {
        $source = @'
class Store {
    // "SELECT masked FROM comments";
    const string Mode = "release";
    const string Create = "CREATE TABLE cafés(id INTEGER)";
    const string Insert = @"INSERT OR IGNORE INTO cafés VALUES (""a"")";
    const string Read = """
        SELECT id
        FROM cafés
        """;
    void Select() {
        string sql = "SELECT id FROM cafés";
        sql += " AND id=?";
        sql += " ORDER BY id LIMIT ?";
        sql = "not a statement";
        string message = "application";
        message += " log";
    }
}
'@
        $path = [IO.Path]::Combine($TestDrive, 'Store.cs')
        $actual = @(Get-QuietSqliteSourceStatement -Source $source -Path $path)
        $expected = @(
            '4|DDL|CREATE TABLE cafés(id INTEGER)'
            '5|Statement|INSERT OR IGNORE INTO cafés VALUES ("a")'
            "6|Statement|SELECT id`nFROM cafés"
            '11|Statement|SELECT id FROM cafés'
            '12|Appended clause| AND id=?'
            '13|Appended clause| ORDER BY id LIMIT ?'
        )
        ($actual.ForEach({ "$($_.Line)|$($_.Kind)|$($_.Sql)" }) -join "`n") | Should -BeExactly ($expected -join "`n")
        ($actual.Path | Select-Object -Unique) | Should -BeExactly $path
    }

    It 'reads a clause appended to sql only, in that exact case' {
        $source = 'class C { void M() { string sql = "SELECT 1"; string SQL = ""; string Sql = ""; sql += " LIMIT 1"; SQL += " LIMIT 2"; Sql += " LIMIT 3"; } }'
        $actual = @(Get-QuietSqliteSourceStatement -Source $source -Path 'Case.cs')
        ($actual.ForEach({ "$($_.Kind)|$($_.Sql)" }) -join "`n") | Should -BeExactly "Statement|SELECT 1`nAppended clause| LIMIT 1"
    }

    It 'extracts a literal unchanged and ignores keyword decoys across reproducible inputs' {
        Invoke-QuietProperty -Name 'SQL literal provenance' -Seed (Get-QuietTestSeed) -Count 64 -Generator {
            param($random)
            $payload = New-QuietRandomString -Random $random -Alphabet 'é*&[]<>"''~` @' -MinLength 0 -MaxLength 32
            @{
                LeadingLines = $random.Next(0, 16)
                Sql = 'SELECT ''' + $payload.Replace("'", "''") + ';--'' FROM events'
            }
        } -Property {
            param($case)
            $source = ("`n" * $case.LeadingLines) + 'class C { string a = "release"; string b = @"' + $case.Sql.Replace('"', '""') + '"; }'
            $actual = @(Get-QuietSqliteSourceStatement -Source $source -Path 'Generated.cs')
            return $actual.Count -eq 1 -and $actual[0].Line -eq $case.LeadingLines + 1 -and
                $actual[0].Kind -ceq 'Statement' -and $actual[0].Path -ceq 'Generated.cs' -and $actual[0].Sql -ceq $case.Sql
        }
    }
}

Describe 'Get-QuietSqliteSchema' {
    It 'binds table names and reads catalog entries, columns and declared references' {
        $database = [pscustomobject]@{ Calls = [Collections.Generic.List[object]]::new() }
        $database | Add-Member -MemberType ScriptMethod -Name Query -Value {
            param($sql, $arguments)
            $this.Calls.Add(@{ Sql = $sql; Arguments = $arguments })
            switch -Wildcard ($sql) {
                '*sqlite_master*' {
                    @(
                        @{ type = 'index'; name = 'some_index'; sql = 'CREATE INDEX some_index ON "étrange ?)"""(code)' }
                        @{
                            type = 'table'
                            name = 'étrange ?)"'
                            sql = @'
CREATE TABLE "étrange ?)"""(
    code TEXT DEFAULT 'CHECK(ignored)',
    "CHECK" INTEGER,
    /* CHECK(ignored) */ CHECK /* retained */ (length(trim(code, ')')) > 0),
    CHECK ([CHECK] >= 0)
)
'@
                        }
                    )
                }
                '*pragma_table_xinfo*' { @{ name = 'code'; type = 'TEXT'; pk = 2; notnull = 1; dflt_value = "'CHECK(ignored)'"; hidden = 0 } }
                '*pragma_foreign_key_list*' { @{ id = 0; target = 'parent'; source_column = 'code'; target_column = 'id' } }
                '*pragma_index_list*' { @{ index_name = 'unique_code'; name = 'code' } }
                default { throw "Unexpected query: $sql" }
            }
        }
        $schema = Get-QuietSqliteSchema -Database $database
        $schema.Objects.Count | Should -Be 2
        $schema.Tables.Count | Should -Be 1
        $schema.Tables[0].Name | Should -BeExactly 'étrange ?)"'
        $schema.Tables[0].Columns[0].pk | Should -Be 2
        $schema.Tables[0].Columns[0].dflt_value | Should -BeExactly "'CHECK(ignored)'"
        $schema.Tables[0].References[0].target | Should -BeExactly 'parent'
        $schema.Tables[0].UniqueColumns[0].name | Should -BeExactly 'code'
        ($schema.Tables[0].Checks -join '|') | Should -BeExactly "CHECK /* retained */ (length(trim(code, ')')) > 0)|CHECK ([CHECK] >= 0)"
        $database.Calls[0].Arguments.Count | Should -Be 0
        $database.Calls[1].Arguments[0] | Should -BeExactly 'étrange ?)"'
        $database.Calls[2].Arguments[0] | Should -BeExactly 'étrange ?)"'
        $database.Calls[3].Arguments[0] | Should -BeExactly 'étrange ?)"'
    }
}

Describe 'Get-QuietSqliteCheckConstraint' {
    It 'reads <Case>' -ForEach @(
        @{ Case = 'a clause that opens the text'; Sql = 'CHECK (a > 0)'; Expected = 'CHECK (a > 0)' }
        @{ Case = 'a clause written in lowercase'; Sql = 'CREATE TABLE t(a, check (a > (0)))'; Expected = 'check (a > (0))' }
        @{ Case = 'nothing from a CHECK keyword that closes the text, whatever opens it'; Sql = '(a) CHECK'; Expected = '' }
        @{ Case = 'nothing from a single word'; Sql = 'CHECK'; Expected = '' }
        @{ Case = 'nothing from an empty text'; Sql = ''; Expected = '' }
    ) {
        $checks = @(& $script:sqliteDocumentationModule { param($Text) Get-QuietSqliteCheckConstraint -Sql $Text } $Sql)
        ($checks -join '|') | Should -BeExactly $Expected
    }
}

Describe 'ConvertTo-QuietSqliteMarkdown' {
    It 'renders one overview diagram and Markdown tables with escaped details and original SQL' {
        $schema = @{
            Objects = @(@{ sql = "CREATE TABLE parent(code TEXT DEFAULT '~~~')`r`n-- définition" })
            Tables = @(
                @{
                    Name = 'child "é📚"'
                    Columns = @(
                        @{ name = 'parent_id'; type = ''; pk = 0; notnull = 0; dflt_value = $null; hidden = 0 }
                        @{ name = 'other'; type = 'TEXT'; pk = 0; notnull = 0; dflt_value = "('x' || '````' || '``'`r`n)"; hidden = 0 }
                        @{ name = 'virt'; type = 'TEXT'; pk = 0; notnull = 0; dflt_value = $null; hidden = 2 }
                        @{ name = 'stored'; type = 'TEXT'; pk = 0; notnull = 0; dflt_value = $null; hidden = 3 }
                        @{ name = 'internal'; type = 'TEXT'; pk = 0; notnull = 0; dflt_value = $null; hidden = 1 }
                    )
                    References = @(
                        @{ id = 0; target = 'parent'; source_column = 'parent_id'; target_column = 'code' }
                        @{ id = 0; target = 'parent'; source_column = 'other'; target_column = 'name' }
                        @{ id = 1; target = 'missing []'; source_column = 'other'; target_column = $null }
                    )
                    UniqueColumns = @(@{ index_name = 'unique_pair'; name = 'parent_id' }, @{ index_name = 'unique_pair'; name = 'other' })
                    Checks = @('CHECK (parent_id >= 0)', "CHECK (other <> 'a|b')")
                }
                @{
                    Name = 'parent'
                    Columns = @(@{ name = 'code'; type = 'TEXT'; pk = 1; notnull = 1; dflt_value = $null; hidden = 0 })
                    References = @()
                    UniqueColumns = @()
                    Checks = @()
                }
            )
        }
        $source = [IO.Path]::Combine($TestDrive, 'folder with space', 'Store.cs')
        $parameters = @{
            Schema = $schema
            Statements = @(
                @{ Path = $source; Line = 9; Kind = 'Statement'; Sql = 'SELECT ?' }
                @{ Path = $source; Line = 10; Kind = 'Appended clause'; Sql = ' AND code=?' }
            )
            OutputPath = [IO.Path]::Combine($TestDrive, 'docs', 'schema.md')
            NoticePath = [IO.Path]::Combine($TestDrive, 'CREDITS.md')
            FromDatabase = $true
        }
        $expected = @'
# QuietCli SQLite schema and queries

<!-- Generated by scripts/Export-SqliteDocumentation.ps1. -->

SQLite catalog read from a QuietCli database opened read-only.

## Schema

```mermaid
flowchart LR
    table0["child #34;é#128218;#34;"]
    table1["parent"]
```

## Tables

### ` child "é📚" `

| Column | Type | Constraints |
| --- | --- | --- |
| ` parent_id ` | — | — |
| ` other ` | ` TEXT ` | ``` DEFAULT ('x' \|\| '``' \|\| '`' ) ``` |
| ` virt ` | ` TEXT ` | ` GENERATED VIRTUAL ` |
| ` stored ` | ` TEXT ` | ` GENERATED STORED ` |
| ` internal ` | ` TEXT ` | ` HIDDEN ` |

**Table constraints**

- ` UNIQUE (parent_id, other) `
- ` FK (parent_id, other) → parent (code, name) `
- ` FK (other) → missing [] `
- ` CHECK (parent_id >= 0) `
- ` CHECK (other <> 'a|b') `

### ` parent `

| Column | Type | Constraints |
| --- | --- | --- |
| ` code ` | ` TEXT ` | ` PK 1 · NOT NULL ` |

## Schema definitions

~~~~sql
CREATE TABLE parent(code TEXT DEFAULT '~~~')
-- définition
~~~~

## Source statements

The inventory includes DDL, prepared statements, transaction commands and appended SQL clauses as they appear in C#.

### Store.cs

- [Store.cs:9](../folder%20with%20space/Store.cs#L9) · Statement

~~~sql
SELECT ?
~~~

- [Store.cs:10](../folder%20with%20space/Store.cs#L10) · Appended clause

~~~sql
 AND code=?
~~~

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
'@ + "`n"
        ConvertTo-QuietSqliteMarkdown @parameters | Should -BeExactly $expected
        $parameters.FromDatabase = $false
        ConvertTo-QuietSqliteMarkdown @parameters | Should -BeExactly ($expected.Replace('a QuietCli database opened read-only', 'a disposable database initialized from the source checkout'))
    }
}

Describe 'Export-QuietSqliteDocumentation' {
    It 'previews without opening a database or writing the report' {
        $target = [IO.Path]::Combine($TestDrive, 'preview.md')
        $missing = [IO.Path]::Combine($TestDrive, 'missing.sqlite')
        Export-QuietSqliteDocumentation -WorkspaceRoot $TestDrive -OutputPath $target -DatabasePath $missing -WhatIf
        [IO.File]::Exists($target) | Should -BeFalse
        [IO.File]::Exists($missing) | Should -BeFalse
    }

    It 'rejects a missing database before changing any existing report' {
        $target = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, 'previous.md')) -Text 'previous report'
        $missing = [IO.Path]::Combine($TestDrive, 'missing.sqlite')
        { Export-QuietSqliteDocumentation -WorkspaceRoot $TestDrive -OutputPath $target -DatabasePath $missing } |
            Should -Throw -ExpectedMessage 'SqliteDocumentationDatabaseMissing*'
        [IO.File]::ReadAllText($target, [Text.Encoding]::UTF8) | Should -BeExactly 'previous report'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a destination that is not Markdown'; Output = 'report.txt'; Expected = 'SqliteDocumentationOutputInvalid*' }
        @{ Case = 'a destination in a missing directory'; Output = 'missing/report.md'; Expected = 'SqliteDocumentationOutputDirectoryMissing*' }
        @{ Case = 'a Markdown destination with an uppercase extension, in a missing directory'; Output = 'missing/REPORT.MD'; Expected = 'SqliteDocumentationOutputDirectoryMissing*' }
    ) {
        { Export-QuietSqliteDocumentation -WorkspaceRoot $TestDrive -OutputPath ([IO.Path]::Combine($TestDrive, $Output)) -Confirm:$false } | Should -Throw -ExpectedMessage $Expected
    }

    It 'refuses the database itself as destination, whatever the case of its path' {
        $target = [IO.Path]::Combine($TestDrive, 'same.md')
        { Export-QuietSqliteDocumentation -WorkspaceRoot $TestDrive -OutputPath $target -DatabasePath ([IO.Path]::Combine($TestDrive, 'SAME.MD')) -Confirm:$false } |
            Should -Throw -ExpectedMessage 'SqliteDocumentationOutputInvalid*'
    }

    It 'names the report and the operation it previews' {
        $target = [IO.Path]::Combine($TestDrive, 'named-preview.md')
        $transcript = [IO.Path]::Combine($TestDrive, 'whatif-' + [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript
        try { Export-QuietSqliteDocumentation -WorkspaceRoot $TestDrive -OutputPath $target -WhatIf } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($transcript) | Should -Match ([regex]::Escape("`"Write SQLite schema and source queries`" on target `"$target`""))
    }

    It 'stops at a failed step instead of going on to the next one' {
        $target = [IO.Path]::Combine($TestDrive, 'stopped.md')
        {
            Use-QuietTestNonTerminatingError -Module $script:sqliteDocumentationModule -Command 'Resolve-QuietWorkspacePath' -Action {
                & $script:sqliteDocumentationModule { param($Root, $Target) Export-QuietSqliteDocumentation -WorkspaceRoot $Root -OutputPath $Target -Confirm:$false } (Get-QuietTestWorkspaceRoot) $target
            }
        } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        [IO.File]::Exists($target) | Should -BeFalse
    }

    It 'creates its scratch directory under the temporary folder, with its own prefix' {
        $scratch = & $script:sqliteDocumentationModule { New-QuietSqliteScratchDirectory }
        try {
            $scratch | Should -BeOfType ([IO.DirectoryInfo])
            $scratch.Exists | Should -BeTrue
            $scratch.Name | Should -BeLike 'quietcli-sqlite-docs-?*'
            $scratch.Parent.FullName.TrimEnd('\', '/') | Should -BeExactly ([IO.Path]::GetTempPath().TrimEnd('\', '/'))
        }
        finally { $scratch.Delete() }
    }

    It 'documents the source schema and leaves an identical report untouched' {
        $directory = [IO.Path]::Combine($TestDrive, 'source-' + [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($directory)
        $target = [IO.Path]::Combine($directory, 'schema.md')
        # The scratch directory is a known one, and the listing of the sources goes through to the real command.
        $script:scratchPath = [IO.Path]::Combine($TestDrive, 'scratch-' + [guid]::NewGuid().ToString('N'))
        Mock New-QuietSqliteScratchDirectory -ModuleName SqliteDocumentation { [IO.Directory]::CreateDirectory($script:scratchPath) }
        Mock Get-ChildItem -ModuleName SqliteDocumentation { Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $LiteralPath -Recurse:$Recurse -File:$File -Filter $Filter }
        $first = Export-QuietSqliteDocumentation -WorkspaceRoot (Get-QuietTestWorkspaceRoot) -OutputPath $target -Confirm:$false
        $first.Changed | Should -BeTrue
        $first.Tables | Should -Be 2
        $first.Statements | Should -BeGreaterThan 0
        Should -Invoke Get-ChildItem -ModuleName SqliteDocumentation -Times 1 -Exactly -ParameterFilter { $Filter -ceq '*.cs' -and $Recurse -and $File }
        Should -Invoke New-QuietSqliteScratchDirectory -ModuleName SqliteDocumentation -Times 1 -Exactly
        [IO.Directory]::Exists($script:scratchPath) | Should -BeFalse -Because 'the disposable database is removed with its directory'
        $report = [IO.File]::ReadAllText($target)
        $report | Should -Match 'CREATE TABLE quiet2_events'
        $report | Should -Match '\]\((?:[^)\s]*/)?CREDITS\.md\)' -Because 'the credits link targets the CREDITS.md of the checkout'
        [IO.File]::ReadAllBytes($target)[0] | Should -Be 0x23 -Because 'the report starts with its title, without a byte order mark'
        $stamp = [datetime]::new(2020, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)
        [IO.File]::SetLastWriteTimeUtc($target, $stamp)
        (Export-QuietSqliteDocumentation -WorkspaceRoot (Get-QuietTestWorkspaceRoot) -OutputPath $target -Confirm:$false).Changed | Should -BeFalse
        [IO.File]::GetLastWriteTimeUtc($target) | Should -Be $stamp -Because 'an identical report is not written again'
        @([IO.Directory]::GetFiles($directory)) | Should -Be @($target) -Because 'the temporary report is always removed'
        # A report that differs only by case is replaced.
        [IO.File]::WriteAllText($target, $report.ToUpperInvariant())
        (Export-QuietSqliteDocumentation -WorkspaceRoot (Get-QuietTestWorkspaceRoot) -OutputPath $target -Confirm:$false).Changed | Should -BeTrue
        [IO.File]::ReadAllText($target) | Should -BeExactly $report
        @([IO.Directory]::GetFiles($directory)) | Should -Be @($target)
        # A report that is not UTF-8 is not compared as if it were.
        [IO.File]::WriteAllBytes($target, [byte[]]@(0x23, 0xFF, 0xFE))
        { Export-QuietSqliteDocumentation -WorkspaceRoot (Get-QuietTestWorkspaceRoot) -OutputPath $target -Confirm:$false } | Should -Throw
        [IO.File]::ReadAllBytes($target) | Should -Be @(0x23, 0xFF, 0xFE)
    }

    It 'documents an existing database opened read-only' {
        $directory = [IO.Path]::Combine($TestDrive, 'database-' + [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($directory)
        $source = [IO.Path]::Combine((Get-QuietTestWorkspaceRoot), 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/engine/SqliteNative.cs')
        $adapter = & $script:sqliteDocumentationModule { param($Text, $Namespace) New-QuietSqliteDocumentationAdapter -Source $Text -AdapterNamespace $Namespace } ([IO.File]::ReadAllText($source, [Text.Encoding]::UTF8)) ('QuietCliDocumentation.Tests_' + [guid]::NewGuid().ToString('N'))
        $databasePath = [IO.Path]::Combine($directory, 'existing.sqlite')
        $database = $adapter::new($databasePath, $true)
        try { $database.Execute('CREATE TABLE kept_rows(id INTEGER PRIMARY KEY)', @()) } finally { $database.Dispose() }
        $target = [IO.Path]::Combine($directory, 'schema.md')
        $result = Export-QuietSqliteDocumentation -WorkspaceRoot (Get-QuietTestWorkspaceRoot) -OutputPath $target -DatabasePath $databasePath -Confirm:$false
        $result.Tables | Should -Be 2 -Because 'opening a new database for writing creates quiet2_events beside the added table'
        $report = [IO.File]::ReadAllText($target)
        $report | Should -Match 'kept_rows'
        $report | Should -Match 'a QuietCli database opened read-only'
    }

    It 'refuses a checkout whose sources hold no SQL statement' {
        $target = [IO.Path]::Combine($TestDrive, 'empty-' + [guid]::NewGuid().ToString('N') + '.md')
        $failure = Use-QuietTestFunctionDouble -Module $script:sqliteDocumentationModule -Doubles @{ 'Get-QuietSqliteSourceStatement' = { } } -Action {
            # Called inside the instance holding the double: the global name can designate another loaded instance.
            try { $null = & $script:sqliteDocumentationModule { param($Root, $Target) Export-QuietSqliteDocumentation -WorkspaceRoot $Root -OutputPath $Target -Confirm:$false } (Get-QuietTestWorkspaceRoot) $target; $null } catch { $_ }
        }
        $failure.Exception.Message | Should -BeExactly 'SqliteDocumentationStatementsMissing'
        [IO.File]::Exists($target) | Should -BeFalse
    }
}
