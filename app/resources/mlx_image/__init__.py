"""AI Illuminati's picture engine in MLX. Families (model code) ship with the app; nothing is downloaded as code."""


def family(manifest):
    from . import zimage
    return {"z-image": zimage.ZImage}[manifest["family"]]
