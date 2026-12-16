"""Failures a command reports to the operator."""


class WorkspaceError(RuntimeError):
    """The workspace could not be inspected (exit 2)."""


class CommandError(RuntimeError):
    """A precondition failed or the command refused to write (exit 1)."""
