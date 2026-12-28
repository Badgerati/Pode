[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'JSON request body key lookup' {
        BeforeEach {
            $PodeContext = @{ Server = @{ BodyParsers = @{} } }
            Set-PodeWebConfiguration -Context $PodeContext -Configuration @{ BodyParsing = @{ CaseInsensitiveJson = $true } }
            $WebEvent = @{ Request = @{ Body = '{"Email":"Ada"}' }; ContentType = 'application/json' }
            $parser = (Get-PodeBodyMiddleware).Logic
            Mock Set-PodeResponseStatus {}
        }

        It 'Keeps case-distinct fields by default on PowerShell Core' -Skip:($PSVersionTable.PSEdition -eq 'Desktop') {
            Set-PodeWebConfiguration -Context $PodeContext -Configuration @{}
            $WebEvent.Request.Body = '{"Email":"first","email":"second"}'
            (. $parser) | Should-BeTrue
            $WebEvent.Data.Email | Should-Be 'first'
            $WebEvent.Data.email | Should-Be 'second'
        }

        It 'Accepts either spelling for a required field when enabled' {
            (. $parser) | Should-BeTrue
            $WebEvent.Data.email | Should-Be 'Ada'
            if (Test-PodeIsPSCore) {
                $WebEvent.Data.ContainsKey('EMAIL') | Should-BeTrue
                $WebEvent.Data['email'] | Should-Be 'Ada'
                ($WebEvent.Data.Keys -ccontains 'Email') | Should-BeTrue
            }
            else {
                $WebEvent.Data | Should-HaveType ([pscustomobject])
            }
        }

        It 'Preserves arrays, nulls and scalar values inside JSON' -Skip:($PSVersionTable.PSEdition -eq 'Desktop') {
            $WebEvent.Request.Body = '[{"Keys":[{"Name":"Ada","Active":false}],"Count":0,"Empty":[],"Other":null}]'
            (. $parser) | Should-BeTrue
            ($WebEvent.Data -is [array]) | Should-BeTrue
            $WebEvent.Data.Length | Should-Be 1
            $item = $WebEvent.Data[0]
            $item['keys'][0].name | Should-Be 'Ada'
            $item['keys'][0].active | Should-BeFalse
            $item['count'] | Should-Be 0
            $item.empty.Length | Should-Be 0
            $item.ContainsKey('OTHER') | Should-BeTrue
            $item.other | Should-BeNull
        }

        It 'Rejects ambiguous casing at any depth with HTTP 400' -ForEach @(
            @{ Body = '{"Email":"one","email":"two"}' }
            @{ Body = '{"People":[{"Name":"one","NAME":"two"}]}' }
        ) {
            $WebEvent.Request.Body = $Body
            (. $parser) | Should-BeFalse
            Should-Invoke Set-PodeResponseStatus -Exactly -Times 1 -ParameterFilter { $Code -eq 400 }
        }

        It 'Leaves a custom JSON parser in control' {
            $PodeContext.Server.BodyParsers['application/json'] = @{ ScriptBlock = { param($body) $body } }
            (. $parser) | Should-BeTrue
            $WebEvent.Data | Should-Be $WebEvent.Request.Body
        }
    }
}
