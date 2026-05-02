@echo off
:: 03-cmd-dispatch.cmd - verifies .cmd dispatch path (.bat shares same code path)
:: Expected: exit_code=0, exec_error=null
echo cmd dispatch test
echo Computer: %COMPUTERNAME%
echo User: %USERNAME%
exit /b 0
