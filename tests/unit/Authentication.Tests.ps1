[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

InModuleScope -ModuleName 'Pode' {
    Describe 'Set-PodeAuthStatus' {
        BeforeAll {
            Mock Move-PodeResponseUrl {}
            Mock Set-PodeResponseStatus {}

            $PodeContext = @{
                Server = @{
                    Authentications = @{
                        Methods = @{
                            ExampleAuth = @{
                                Failure = @{ Url = '/url' }
                                Success = @{ Url = '/url' }
                                Cache   = @{}
                            }
                        }
                    }
                }
            }
        }

        It 'Redirects to a failure URL' {
            Set-PodeAuthStatus -StatusCode 500 -Name ExampleAuth | Should -Be $false
            Should -Invoke Move-PodeResponseUrl -Times 1 -Scope It
            Should -Invoke Set-PodeResponseStatus -Times 0 -Scope It
        }

        It 'Sets status to failure' {
            Set-PodeAuthStatus -StatusCode 500 -Name ExampleAuth | Should -Be $false
            Should -Invoke Move-PodeResponseUrl -Times 1 -Scope It
            Should -Invoke Set-PodeResponseStatus -Times 0 -Scope It
        }

        It 'Redirects to a success URL' {
            Set-PodeAuthStatus -Name ExampleAuth -LoginRoute | Should -Be $false
            Should -Invoke Move-PodeResponseUrl -Times 1 -Scope It
            Should -Invoke Set-PodeResponseStatus -Times 0 -Scope It
        }

        It 'Returns true for next middleware' {
            Set-PodeAuthStatus -Name ExampleAuth -NoSuccessRedirect | Should -Be $true
            Should -Invoke Move-PodeResponseUrl -Times 0 -Scope It
            Should -Invoke Set-PodeResponseStatus -Times 0 -Scope It
        }
    }

    Describe 'Get-PodeAuthBasicType' {
        It 'Returns form auth type' {
            $result = Get-PodeAuthBasicType
            $result | Should -Not -Be $null
            $result.GetType().Name | Should -Be 'ScriptBlock'
        }
    }

    Describe 'Get-PodeAuthFormType' {
        It 'Returns basic auth type' {
            $result = Get-PodeAuthFormType
            $result | Should -Not -Be $null
            $result.GetType().Name | Should -Be 'ScriptBlock'
        }
    }

    Describe 'Get-PodeAuthInbuiltMethod' {
        It 'Returns Windows AD auth' {
            $result = Get-PodeAuthWindowsADMethod
            $result | Should -Not -Be $null
            $result.GetType().Name | Should -Be 'ScriptBlock'
        }
    }

    Describe 'Get-PodeAuthADQuery' {
        It 'Matches user and machine accounts by sAMAccountName' {
            Get-PodeAuthADQuery -Username 'jsnow' |
                Should -Be '(&(|(sAMAccountType=805306368)(sAMAccountType=805306369))(sAMAccountName=jsnow))'
        }

        It 'Keeps the trailing $ of computer and managed service accounts' {
            Get-PodeAuthADQuery -Username 'WEB01$' | Should -BeLike '*(sAMAccountName=WEB01$))'
        }

        It 'Escapes LDAP filter special characters' {
            Get-PodeAuthADQuery -Username 'a*b(c)d\e' | Should -BeLike '*(sAMAccountName=a\2ab\28c\29d\5ce))'
        }
    }

    Describe 'Get-PodeAuthMiddlewareScript' {
        It 'Returns auth middleware' {
            $result = Get-PodeAuthMiddlewareScript
            $result | Should -Not -Be $null
            $result.GetType().Name | Should -Be 'ScriptBlock'
        }
    }

    Describe 'Remove-PodeAuthSession' {
        It 'Removes the user, and kills the session' {
            Mock Revoke-PodeSession {}

            $WebEvent = @{
                Auth    = @{ User = @{} }
                Session = @{
                    Data = @{
                        Auth = @{ User = @{} }
                    }
                }
            }

            Remove-PodeAuthSession

            $WebEvent.Auth.Count | Should -Be 0
            $WebEvent.Auth.User | Should -Be $null
            $WebEvent.Session.Data.Auth | Should -Be $null

            Should -Invoke Revoke-PodeSession -Times 1 -Scope It
        }

        It 'Removes the user, and kills the session, redirecting to root' {
            Mock Revoke-PodeSession {}

            $WebEvent = @{
                Auth    = @{ User = @{} }
                Session = @{
                    Data = @{
                        Auth = @{ User = @{} }
                    }
                }
                Request = @{
                    Url = @{ AbsolutePath = '/' }
                }
            }

            Remove-PodeAuthSession

            $WebEvent.Auth.Count | Should -Be 0
            $WebEvent.Auth.User | Should -Be $null
            $WebEvent.Session.Data.Auth | Should -Be $null

            Should -Invoke Revoke-PodeSession -Times 1 -Scope It
        }
    }

    Describe 'Test-PodeJwt' {
        It 'No exception - successful validation' {
            (Test-PodeJwt @{}) | Should -Be $null
        }

        It 'Throws exception - the JWT has expired' {
            # "exp" (Expiration Time) Claim
            { Test-PodeJwt @{exp = 1 } } | Should -Throw -ExceptionType ([System.Exception]) -ExpectedMessage $PodeLocale.jwtExpiredExceptionMessage
        }

        It 'Throws exception - the JWT is not yet valid for use' {
            # "nbf" (Not Before) Claim
            { Test-PodeJwt @{nbf = 99999999999 } } | Should -Throw -ExceptionType ([System.Exception]) -ExpectedMessage $PodeLocale.jwtNotYetValidExceptionMessage
        }
    }


    Describe 'Expand-PodeAuthMerge Tests' {
        BeforeAll {
            # Mock the $PodeContext variable
            $PodeContext = @{
                Server = @{
                    Authentications = @{
                        Methods = @{
                            BasicAuth        = @{ Name = 'BasicAuth'; merged = $false }
                            ApiKeyAuth       = @{ Name = 'ApiKeyAuth'; merged = $false }
                            CustomMergedAuth = @{ Name = 'CustomMergedAuth'; merged = $true; Authentications = @('BasicAuth', 'ApiKeyAuth') }
                        }
                    }
                }
            }
        }

        It 'Expands discrete authentication methods correctly' {
            $expandedAuthNames = Expand-PodeAuthMerge -Names @('BasicAuth', 'ApiKeyAuth')
            $expandedAuthNames | Should -Contain 'BasicAuth'
            $expandedAuthNames | Should -Contain 'ApiKeyAuth'
            $expandedAuthNames.Count | Should -Be 2
        }

        It 'Expands merged authentication methods into individual components' {
            $expandedAuthNames = Expand-PodeAuthMerge -Names @('CustomMergedAuth')
            $expandedAuthNames | Should -Contain 'BasicAuth'
            $expandedAuthNames | Should -Contain 'ApiKeyAuth'
            $expandedAuthNames.Count | Should -Be 2
        }

        It 'Handles anonymous access special case' {
            $expandedAuthNames = Expand-PodeAuthMerge -Names @('%_allowanon_%')
            $expandedAuthNames | Should -Contain '%_allowanon_%'
            $expandedAuthNames.Count | Should -Be 1
        }

        It 'Handles empty and invalid inputs' {
            { Expand-PodeAuthMerge -Names @() } | Should -Throw
            { Expand-PodeAuthMerge -Names @('NonExistentAuth') } | Should -Throw
        }
    }

    Describe 'Get-PodeOAuth2RedirectHost' {
        BeforeEach {
            Mock Get-PodeEndpointUrl { return 'https://localhost:443/' }
            $PodeContext = @{ Server = @{ IsIIS = $false; IsHeroku = $false } }
            $WebEvent = @{
                Request = @{
                    Url = [uri]'https://app.contoso.com:443/login'
                }
            }
        }

        It 'Leaves absolute RedirectUrl unchanged' {
            Get-PodeOAuth2RedirectHost -RedirectUrl 'https://fixed.example.com/cb' -Options @{} | Should -Be 'https://fixed.example.com/cb'
        }

        It 'Defaults to Get-PodeEndpointUrl when no redirect options are set' {
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options @{} | Should -Be 'https://localhost:443/oauth2/callback'
        }

        It 'Uses RedirectBaseUrl when configured regardless of request host' {
            $opts = @{ Redirect = @{ BaseUrl = 'https://proxy.contoso.com/'; FromRequest = $false; AllowedHosts = @() } }
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $opts | Should -Be 'https://proxy.contoso.com/oauth2/callback'
        }

        It 'Uses request origin when RedirectFromRequest is set and host is allowed (omits default port, keeps non-default port)' {
            $opts = @{ Redirect = @{ BaseUrl = $null; FromRequest = $true; AllowedHosts = @('app.contoso.com', '10.0.0.5') } }
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $opts | Should -Be 'https://app.contoso.com/oauth2/callback'

            $WebEvent.Request.Url = [uri]'http://10.0.0.5:8080/login'
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $opts | Should -Be 'http://10.0.0.5:8080/oauth2/callback'
        }

        It 'Falls back to default endpoint when request host is not in RedirectAllowedHosts' {
            $WebEvent.Request.Url = [uri]'https://evil.example.net/login'
            $opts = @{ Redirect = @{ BaseUrl = $null; FromRequest = $true; AllowedHosts = @('app.contoso.com') } }
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $opts | Should -Be 'https://localhost:443/oauth2/callback'
        }

        It 'Matches IPv6 hosts both with and without brackets' {
            $WebEvent.Request.Url = [uri]'https://[::1]:443/login'
            $optsBare = @{ Redirect = @{ BaseUrl = $null; FromRequest = $true; AllowedHosts = @('::1') } }
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $optsBare | Should -Be 'https://[::1]/oauth2/callback'

            $optsBracketed = @{ Redirect = @{ BaseUrl = $null; FromRequest = $true; AllowedHosts = @('[::1]') } }
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $optsBracketed | Should -Be 'https://[::1]/oauth2/callback'
        }

        It 'Supports pinning host:port in RedirectAllowedHosts' {
            $opts = @{ Redirect = @{ BaseUrl = $null; FromRequest = $true; AllowedHosts = @('app.contoso.com:8443') } }

            $WebEvent.Request.Url = [uri]'https://app.contoso.com:8443/login'
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $opts | Should -Be 'https://app.contoso.com:8443/oauth2/callback'

            $WebEvent.Request.Url = [uri]'https://app.contoso.com:9999/login'
            Get-PodeOAuth2RedirectHost -RedirectUrl '/oauth2/callback' -Options $opts | Should -Be 'https://localhost:443/oauth2/callback'
        }

        It 'Validates RedirectFromRequest, RedirectAllowedHosts, and RedirectBaseUrl in New-PodeAuthOAuth2Scheme' {
            { New-PodeAuthOAuth2Scheme -ClientId 'id' -ClientSecret 'sec' -AuthoriseUrl 'https://idp/auth' -TokenUrl 'https://idp/token' -RedirectFromRequest } |
                Should -Throw -ExpectedMessage $PodeLocale.oauth2RedirectAllowedHostsRequiredExceptionMessage

            { New-PodeAuthOAuth2Scheme -ClientId 'id' -ClientSecret 'sec' -AuthoriseUrl 'https://idp/auth' -TokenUrl 'https://idp/token' -RedirectFromRequest -RedirectAllowedHosts 'app' -RedirectBaseUrl 'https://app.contoso.com' } |
                Should -Throw -ExpectedMessage $PodeLocale.oauth2RedirectBaseUrlAndFromRequestConflictExceptionMessage

            { New-PodeAuthOAuth2Scheme -ClientId 'id' -ClientSecret 'sec' -AuthoriseUrl 'https://idp/auth' -TokenUrl 'https://idp/token' -RedirectBaseUrl 'ftp://app.contoso.com' } |
                Should -Throw -ExpectedMessage ($PodeLocale.oauth2InvalidRedirectBaseUrlExceptionMessage -f 'ftp://app.contoso.com')
        }
    }
}