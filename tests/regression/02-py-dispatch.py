# 02-py-dispatch.py — verifies .py dispatch via py launcher (or non-stub python)
# Expected: exit_code=0, exec_error=null, Python version printed
import sys
import os

print("py dispatch test")
print(f"Python version: {sys.version}")
print(f"Python executable: {sys.executable}")
print(f"Computer: {os.environ.get('COMPUTERNAME', 'unknown')}")
sys.exit(0)
