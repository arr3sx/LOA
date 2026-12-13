#!/usr/bin/env python3
"""Reset Android-leftover DRM plane/CRTC properties (such as Unisoc AFBC header size and CTM) before Linux KMS startup."""
import ctypes
import os
import sys

DRM_MODE_OBJECT_CRTC = 0xCCCCCCCC
DRM_MODE_OBJECT_PLANE = 0xEEEEEEEE
DRM_CLIENT_CAP_UNIVERSAL_PLANES = 2
DRM_CLIENT_CAP_ATOMIC = 3

RESET_ZERO_PROPS = {
    'FBC header size RGB',
    'FBC header size Y',
    'FBC header size UV',
    'pallete enable',
    'secure enable',
    'CTM',
}


class DrmModeRes(ctypes.Structure):
    _fields_ = [
        ('count_fbs', ctypes.c_int), ('fbs', ctypes.POINTER(ctypes.c_uint32)),
        ('count_crtcs', ctypes.c_int), ('crtcs', ctypes.POINTER(ctypes.c_uint32)),
        ('count_connectors', ctypes.c_int), ('connectors', ctypes.POINTER(ctypes.c_uint32)),
        ('count_encoders', ctypes.c_int), ('encoders', ctypes.POINTER(ctypes.c_uint32)),
        ('min_width', ctypes.c_uint32), ('max_width', ctypes.c_uint32),
        ('min_height', ctypes.c_uint32), ('max_height', ctypes.c_uint32),
    ]


class DrmModePlaneRes(ctypes.Structure):
    _fields_ = [('count_planes', ctypes.c_uint32), ('planes', ctypes.POINTER(ctypes.c_uint32))]


class DrmModeObjProps(ctypes.Structure):
    _fields_ = [
        ('count_props', ctypes.c_uint32),
        ('props', ctypes.POINTER(ctypes.c_uint32)),
        ('prop_values', ctypes.POINTER(ctypes.c_uint64)),
    ]


class DrmModeProp(ctypes.Structure):
    _fields_ = [
        ('prop_id', ctypes.c_uint32), ('flags', ctypes.c_uint32),
        ('name', ctypes.c_char * 32),
        ('count_values', ctypes.c_int), ('values', ctypes.POINTER(ctypes.c_uint64)),
        ('count_enums', ctypes.c_int), ('enums', ctypes.c_void_p),
        ('count_blobs', ctypes.c_int), ('blob_ids', ctypes.POINTER(ctypes.c_uint32)),
    ]


def reset_drm_device(dev_path='/dev/dri/card0'):
    try:
        drm = ctypes.CDLL('libdrm.so.2')
    except OSError:
        return 0
    drm.drmSetClientCap.argtypes = [ctypes.c_int, ctypes.c_uint64, ctypes.c_uint64]
    drm.drmModeGetResources.argtypes = [ctypes.c_int]
    drm.drmModeGetResources.restype = ctypes.POINTER(DrmModeRes)
    drm.drmModeGetPlaneResources.argtypes = [ctypes.c_int]
    drm.drmModeGetPlaneResources.restype = ctypes.POINTER(DrmModePlaneRes)
    drm.drmModeObjectGetProperties.argtypes = [ctypes.c_int, ctypes.c_uint32, ctypes.c_uint32]
    drm.drmModeObjectGetProperties.restype = ctypes.POINTER(DrmModeObjProps)
    drm.drmModeGetProperty.argtypes = [ctypes.c_int, ctypes.c_uint32]
    drm.drmModeGetProperty.restype = ctypes.POINTER(DrmModeProp)
    drm.drmModeAtomicAlloc.restype = ctypes.c_void_p
    drm.drmModeAtomicAddProperty.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint64]
    drm.drmModeAtomicCommit.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p]
    drm.drmModeAtomicFree.argtypes = [ctypes.c_void_p]

    fd = os.open(dev_path, os.O_RDWR)
    try:
        drm.drmSetClientCap(fd, DRM_CLIENT_CAP_UNIVERSAL_PLANES, 1)
        drm.drmSetClientCap(fd, DRM_CLIENT_CAP_ATOMIC, 1)
        req = drm.drmModeAtomicAlloc()
        if not req:
            return 0
        changes = 0
        try:
            objects = []
            res = drm.drmModeGetResources(fd)
            if res:
                for i in range(res.contents.count_crtcs):
                    objects.append((res.contents.crtcs[i], DRM_MODE_OBJECT_CRTC))
            pres = drm.drmModeGetPlaneResources(fd)
            if pres:
                for i in range(pres.contents.count_planes):
                    objects.append((pres.contents.planes[i], DRM_MODE_OBJECT_PLANE))
            for obj_id, obj_type in objects:
                op = drm.drmModeObjectGetProperties(fd, obj_id, obj_type)
                if not op:
                    continue
                for i in range(op.contents.count_props):
                    pid = op.contents.props[i]
                    val = op.contents.prop_values[i]
                    if val == 0:
                        continue
                    p = drm.drmModeGetProperty(fd, pid)
                    if not p:
                        continue
                    name = p.contents.name.decode(errors='replace')
                    if name in RESET_ZERO_PROPS:
                        drm.drmModeAtomicAddProperty(req, obj_id, pid, 0)
                        changes += 1
            if changes:
                rc = drm.drmModeAtomicCommit(fd, req, 0, None)
                print(f'LOA DRM reset: cleared {changes} properties on {dev_path} (rc={rc})')
        finally:
            drm.drmModeAtomicFree(req)
    finally:
        os.close(fd)
    return 0


if __name__ == '__main__':
    path = sys.argv[1] if len(sys.argv) > 1 else '/dev/dri/card0'
    sys.exit(reset_drm_device(path))
