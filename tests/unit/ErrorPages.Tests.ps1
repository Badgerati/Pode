[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Strict error page content negotiation' {
        BeforeEach {
            $settings = @{ StrictContentTyping = $true; Routes = @{} }
            $PodeContext = @{ Server = @{ Web = @{ ErrorPages = $settings }; InbuiltDrives = @{}; PodeModule = (Get-Module Pode) } }
            $WebEvent = @{ Request = @{ Headers = @{} }; Path = '/example' }
            Mock Add-PodeHeader {}
        }

        It 'Chooses <Expected> for Accept <Accept> and body type <BodyType>' -ForEach @(
            @{ Accept = 'application/json'; BodyType = ''; Expected = 'application/json' }
            @{ Accept = 'text/html'; BodyType = 'application/json'; Expected = 'text/html' }
            @{ Accept = 'text/html; q=0.2, application/xml;Q=0.8'; BodyType = ''; Expected = 'application/xml' }
            @{ Accept = 'application/xml, application/json'; BodyType = ''; Expected = 'application/xml' }
            @{ Accept = 'application/*'; BodyType = 'text/html'; Expected = 'application/json' }
            @{ Accept = 'application/json;q=0, */*'; BodyType = 'application/json'; Expected = 'text/html' }
            @{ Accept = 'application/*;q=0.8, application/json;q=0.2, text/html;q=0.5'; BodyType = ''; Expected = 'application/xml' }
            @{ Accept = 'application/json;q=oops, text/html'; BodyType = 'application/json'; Expected = 'text/html' }
            @{ Accept = 'text/html; foo="a,b";q=0.5, application/json'; BodyType = ''; Expected = 'application/json' }
            @{ Accept = 'application/unknown, application/json;q=0.5'; BodyType = ''; Expected = 'application/json' }
            @{ Accept = '*/*'; BodyType = 'application/json'; Expected = 'application/json' }
            @{ Accept = ''; BodyType = 'application/json'; Expected = 'application/json' }
            @{ Accept = 'not a media type'; BodyType = 'application/xml'; Expected = 'application/xml' }
        ) {
            $WebEvent.ContentType = $BodyType
            $WebEvent.Request.Headers.Accept = $Accept
            (Find-PodeErrorPage -Code 404).ContentType | Should-Be $Expected
        }

        It 'Keeps explicit, route and pattern settings ahead of Accept' {
            $WebEvent.Request.Headers.Accept = 'application/json'
            $settings.Routes['^/example$'] = 'application/xml'
            $WebEvent.ErrorType = 'text/html'
            (Find-PodeErrorPage -Code 404 -ContentType 'application/xml').ContentType | Should-Be 'application/xml'
            (Find-PodeErrorPage -Code 404).ContentType | Should-Be 'text/html'
            $WebEvent.ErrorType = $null
            (Find-PodeErrorPage -Code 404).ContentType | Should-Be 'application/xml'
            Should-Invoke Add-PodeHeader -Times 0 -Exactly
        }

        It 'Ignores Accept when strict typing is disabled' {
            $settings.StrictContentTyping = $false
            $settings.Default = 'application/xml'
            $WebEvent.Request.Headers.Accept = 'application/json'
            (Find-PodeErrorPage -Code 404).ContentType | Should-Be 'application/xml'
            Should-Invoke Add-PodeHeader -Times 0 -Exactly
        }

        It 'Does not serve an explicitly excluded default' {
            $settings.Default = 'application/json'
            $WebEvent.Request.Headers.Accept = '*/*;q=0'
            Find-PodeErrorPage -Code 404 | Should-BeNull
        }

        It 'Preserves Vary values on serverless responses' {
            $PodeContext.Server.IsServerless = $true
            $WebEvent.Response = @{ Headers = @{ Vary = 'Origin' } }
            $WebEvent.Request.Headers.Accept = 'application/json'
            (Find-PodeErrorPage -Code 404).ContentType | Should-Be 'application/json'
            Should-Invoke Add-PodeHeader -Times 1 -Exactly -ParameterFilter { $Name -eq 'Vary' -and $Value -eq 'Origin, Accept' }
        }

        It 'Uses an available custom page and varies the response by Accept' {
            $PodeContext.Server.InbuiltDrives.errors = $TestDrive
            Set-Content -LiteralPath (Join-Path $TestDrive '404.txt') -Value 'Not found'
            $WebEvent.Request.Headers.Accept = 'text/plain'
            $page = Find-PodeErrorPage -Code 404
            $page.ContentType | Should-Be 'text/plain'
            (Split-Path -Leaf $page.Path) | Should-Be '404.txt'
            Should-Invoke Add-PodeHeader -Times 1 -Exactly -ParameterFilter { $Name -eq 'Vary' -and $Value -eq 'Accept' }
        }
    }
}
