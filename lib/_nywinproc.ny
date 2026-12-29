# nython: module    (import it by name: it runs in a module scope of its own)
# nython: python    (Python's binding rule: a name a function binds is its local - round 85)
# lib/_nywinproc.ny - the Windows equivalents of the POSIX process-control
# signals, over ctypes (round 92).  No dependency on psutil: nysys' governor
# and the psutil Windows backend (lib/_pswindows.ny) both use it.
#
#     import _nywinproc as wp
#     wp.suspend(pid)      # SIGSTOP:  NtSuspendProcess
#     wp.resume(pid)       # SIGCONT:  NtResumeProcess
#     wp.terminate(pid, code=15)       # SIGTERM/SIGKILL: TerminateProcess
#     wp.get_priority(pid) / wp.set_priority(pid, cls)     # nice
#
# Every function raises PermissionError (access denied) or ProcessLookupError
# (no such process) so a caller written for POSIX's os.kill handles it as it
# handles that.  Windows only: importing it elsewhere raises ImportError.

import os
import sys

if os.name != "nt":
    raise ImportError("_nywinproc is for Windows")

import ctypes

# access rights
PROCESS_TERMINATE = 0x0001
PROCESS_SET_INFORMATION = 0x0200
PROCESS_QUERY_INFORMATION = 0x0400
PROCESS_SUSPEND_RESUME = 0x0800
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
SYNCHRONIZE = 0x00100000

# priority classes (psutil's names)
ABOVE_NORMAL_PRIORITY_CLASS = 0x8000
BELOW_NORMAL_PRIORITY_CLASS = 0x4000
HIGH_PRIORITY_CLASS = 0x0080
IDLE_PRIORITY_CLASS = 0x0040
NORMAL_PRIORITY_CLASS = 0x0020
REALTIME_PRIORITY_CLASS = 0x0100

ERROR_ACCESS_DENIED = 5
ERROR_INVALID_PARAMETER = 87

_k32 = ctypes.WinDLL("kernel32", use_last_error=True)
_nt = ctypes.WinDLL("ntdll", use_last_error=True)

_k32.OpenProcess.restype = ctypes.c_void_p
_k32.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int32, ctypes.c_uint32]
_k32.CloseHandle.restype = ctypes.c_int32
_k32.CloseHandle.argtypes = [ctypes.c_void_p]
_k32.TerminateProcess.restype = ctypes.c_int32
_k32.TerminateProcess.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
_k32.GetExitCodeProcess.restype = ctypes.c_int32
_k32.GetExitCodeProcess.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
_k32.GetPriorityClass.restype = ctypes.c_uint32
_k32.GetPriorityClass.argtypes = [ctypes.c_void_p]
_k32.SetPriorityClass.restype = ctypes.c_int32
_k32.SetPriorityClass.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
_nt.NtSuspendProcess.restype = ctypes.c_int32
_nt.NtSuspendProcess.argtypes = [ctypes.c_void_p]
_nt.NtResumeProcess.restype = ctypes.c_int32
_nt.NtResumeProcess.argtypes = [ctypes.c_void_p]

# an NTSTATUS the callers see as an error
_STATUS_ACCESS_DENIED = 0xC0000022


def _open(pid, access):
    if pid <= 0:
        raise PermissionError(13, "access denied (pid %d)" % pid)
    h = _k32.OpenProcess(access, 0, pid)
    if not h:
        err = ctypes.get_last_error()
        if err == ERROR_ACCESS_DENIED:
            raise PermissionError(13, "access denied (pid %d)" % pid)
        if err == ERROR_INVALID_PARAMETER:
            raise ProcessLookupError(3, "no such process (pid %d)" % pid)
        raise OSError(0, "OpenProcess(%d) failed: Win32 error %d" % (pid, err))
    return h


def _status_check(status, pid, what):
    status = status & 0xFFFFFFFF
    if status == 0:
        return
    if status == _STATUS_ACCESS_DENIED:
        raise PermissionError(13, "%s: access denied (pid %d)" % (what, pid))
    raise OSError(0, "%s failed for pid %d: NTSTATUS 0x%08X" % (what, pid, status))


def suspend(pid):
    """Freeze every thread of the process (POSIX's SIGSTOP)."""
    h = _open(pid, PROCESS_SUSPEND_RESUME)
    try:
        _status_check(_nt.NtSuspendProcess(h), pid, "NtSuspendProcess")
    finally:
        _k32.CloseHandle(h)


def resume(pid):
    """Let a suspended process run again (POSIX's SIGCONT)."""
    h = _open(pid, PROCESS_SUSPEND_RESUME)
    try:
        _status_check(_nt.NtResumeProcess(h), pid, "NtResumeProcess")
    finally:
        _k32.CloseHandle(h)


def terminate(pid, code=15):
    """End the process at once with exit status `code` (SIGTERM and SIGKILL:
    Windows has one way to do it)."""
    h = _open(pid, PROCESS_TERMINATE)
    try:
        if not _k32.TerminateProcess(h, code):
            err = ctypes.get_last_error()
            if err == ERROR_ACCESS_DENIED:
                # a process that already ended answers "access denied" too
                if _exit_code(pid) is not None:
                    raise ProcessLookupError(3, "no such process (pid %d)" % pid)
                raise PermissionError(13, "access denied (pid %d)" % pid)
            raise OSError(0, "TerminateProcess(%d) failed: Win32 error %d" % (pid, err))
    finally:
        _k32.CloseHandle(h)


def _exit_code(pid):
    """The exit status of a process that has ended, None while it runs."""
    try:
        h = _open(pid, PROCESS_QUERY_LIMITED_INFORMATION)
    except (PermissionError, ProcessLookupError):
        return None
    try:
        code = ctypes.c_uint32(0)
        if not _k32.GetExitCodeProcess(h, ctypes.byref(code)):
            return None
        if code.value == 259:      # STILL_ACTIVE
            return None
        return code.value
    finally:
        _k32.CloseHandle(h)


def get_priority(pid):
    """The process's priority class (one of the *_PRIORITY_CLASS constants)."""
    h = _open(pid, PROCESS_QUERY_LIMITED_INFORMATION)
    try:
        cls = _k32.GetPriorityClass(h)
        if cls == 0:
            raise OSError(0, "GetPriorityClass(%d) failed: Win32 error %d" % (pid, ctypes.get_last_error()))
        return cls
    finally:
        _k32.CloseHandle(h)


def set_priority(pid, cls):
    h = _open(pid, PROCESS_SET_INFORMATION)
    try:
        if not _k32.SetPriorityClass(h, cls):
            err = ctypes.get_last_error()
            if err == ERROR_ACCESS_DENIED:
                raise PermissionError(13, "access denied (pid %d)" % pid)
            raise OSError(0, "SetPriorityClass(%d) failed: Win32 error %d" % (pid, err))
    finally:
        _k32.CloseHandle(h)


# POSIX nice values onto the classes (what a governor means by "lower my priority")
_NICE_TO_CLASS = ((-15, REALTIME_PRIORITY_CLASS), (-10, HIGH_PRIORITY_CLASS), (-3, ABOVE_NORMAL_PRIORITY_CLASS),
                  (3, NORMAL_PRIORITY_CLASS), (10, BELOW_NORMAL_PRIORITY_CLASS))


def nice_to_class(nice):
    for limit, cls in _NICE_TO_CLASS:
        if nice < limit:
            return cls
    return IDLE_PRIORITY_CLASS
