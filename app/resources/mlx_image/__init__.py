"""AI Illuminati's picture engine in MLX. Families (model code) ship with the app; nothing is downloaded as code."""


FAMILIES = ("z-image", "qwen-image-2.1")


def family(manifest):
    if manifest["family"] == "qwen-image-2.1":
        from . import qwen21
        return qwen21.Qwen21
    from . import zimage
    return {"z-image": zimage.ZImage}[manifest["family"]]
