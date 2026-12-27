"""Local screen inference: a small local vision model that watches the screen change and answers one action at a time.

engine.py   the session (keyframe, changes appended to the model's memory, constrained decisions) and its MLX backend
grammar.py  the one answer the model may give (standard library only)
server.py   HTTP on 127.0.0.1 for the app, started by mlx_cluster.py `serve --engine eye`
Its own venv (eye-venv-*, mlx-vlm) beside the helper's mlx-lm venvs: mlx-vlm pins newer transformers and more.
"""
