@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # The build and test scripts run in a console, so writing to the host is intended
        'PSAvoidUsingWriteHost'
    )
    Rules        = @{
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('5.1', '7.0')
        }
    }
}
