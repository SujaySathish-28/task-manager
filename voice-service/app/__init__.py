"""Taskflow Voice Service.

An independent FastAPI service that provides multilingual speech-to-text,
automatic language detection, and authenticated forwarding of interpreted voice
commands to the existing Express API.  It never connects to MongoDB directly and
never executes task-management logic on its own.
"""