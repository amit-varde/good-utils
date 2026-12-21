"""Failures ``gu spend`` reports to the operator."""


class SpendError(RuntimeError):
    """The data could not be read or priced (exit 2). No partial total is shown."""


class SetupError(RuntimeError):
    """A precondition is not met, such as ``ccusage`` not being installed (exit 1)."""
