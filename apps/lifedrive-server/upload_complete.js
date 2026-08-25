((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    const DRIVE_WORK_ROOT = "/appDrive"
    const MAX_SIZE = Number.MAX_SAFE_INTEGER

    function mimeiUrl(mid, version, path) {
        return "mm://" + mid + ":" + version + (path.charAt(0) === "/" ? path : "/" + path)
    }

    function requestIdOf(value) {
        return value && typeof value.request_id === "string" && value.request_id.length <= 128
            ? value.request_id
            : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000)
    }

    function response(success, requestId, data, error) {
        const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }
        if (success) result.data = data
        else result.error = error
        return result
    }

    function normalizeFilePath(value) {
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (!parts.length || parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }

    function parentPath(path) {
        const index = path.lastIndexOf("/")
        return index <= 0 ? "/" : path.slice(0, index)
    }

    function baseName(path) {
        return path.slice(path.lastIndexOf("/") + 1)
    }

    function ensureDirectory(authSid, path) {
        if (path === "/") return
        const parts = path.split("/").filter(Boolean)
        let current = ""
        for (let index = 0; index < parts.length; index += 1) {
            current += "/" + parts[index]
            try { lapi.FilesMkdir(authSid, current, false) }
            catch (error) {
                try { lapi.FilesStat(authSid, current) }
                catch (_) { throw error }
            }
        }
    }

    function closeFile(handle) {
        if (!handle) return
        try { if (typeof lapi.MFClose === "function") lapi.MFClose(handle); else lapi.MMClose(handle) } catch (_) {}
    }

    function kindOf(name, requestedKind) {
        if (["image", "video", "audio", "pdf", "file"].includes(requestedKind)) return requestedKind
        const extension = name.toLowerCase().split(".").pop()
        if (["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"].includes(extension)) return "image"
        if (["mp4", "mov", "m4v", "webm", "mkv", "avi"].includes(extension)) return "video"
        if (["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"].includes(extension)) return "audio"
        if (extension === "pdf") return "pdf"
        return "file"
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const uploadId = typeof safeRequest.upload_id === "string" ? safeRequest.upload_id : ""
    const declaredSize = Number(safeRequest.size)
    let authSid = ""
    let driveMid = ""
    let stage = "validate_request"

    if (!uploadId || !Number.isFinite(declaredSize) || declaredSize < 0 || declaredSize > MAX_SIZE) {
        return response(false, requestId, null, { code: "lifedrive.request.invalid_completion", message_key: "error.request.invalid_completion", retryable: false })
    }

    try {
        stage = "normalize_target"
        const targetPath = normalizeFilePath(safeRequest.target_path)
        stage = "verify_size"
        const actualSize = Number(lapi.MFGetSize(uploadId))
        if (actualSize !== declaredSize) {
            return response(false, requestId, null, { code: "lifedrive.upload.size_mismatch", message_key: "error.upload.size_mismatch", retryable: true, details: { expected: declaredSize, actual: actualSize } })
        }

        stage = "authorize"
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) {
            return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        }

        stage = "open_drive"
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened
        driveMid = opened.data.drive_mid
        authSid = lapi.BELoginAsAuthor()
        const workPath = DRIVE_WORK_ROOT + targetPath

        stage = "ensure_parent"
        ensureDirectory(authSid, DRIVE_WORK_ROOT + (parentPath(targetPath) === "/" ? "" : parentPath(targetPath)))
        stage = "check_conflict"
        try {
            lapi.FilesStat(authSid, workPath)
            return response(false, requestId, null, { code: "lifedrive.file.already_exists", message_key: "error.file.already_exists", retryable: false, details: { path: targetPath } })
        } catch (_) {}

        stage = "copy_to_drive"
        const cid = lapi.MFTemp2Files(uploadId, workPath)
        stage = "flush_drive"
        const rootCid = lapi.FilesFlush(authSid, DRIVE_WORK_ROOT)
        stage = "commit_drive"
        const version = lapi.MFSetCid(authSid, driveMid, rootCid)
        stage = "verify_commit"
        lapi.FilesStat(authSid, mimeiUrl(driveMid, "last", targetPath))
        const now = new Date().toISOString()
        const name = baseName(targetPath)
        const item = {
            object_id: targetPath,
            path: targetPath,
            kind: kindOf(name, safeRequest.kind),
            display_name: name,
            parent_id: parentPath(targetPath) === "/" ? "root" : parentPath(targetPath),
            parent_path: parentPath(targetPath) === "/" ? "root" : parentPath(targetPath),
            media_type: typeof safeRequest.mime_type === "string" && safeRequest.mime_type ? safeRequest.mime_type.slice(0, 128) : "application/octet-stream",
            plaintext_size: actualSize,
            content_id: cid,
            created_at: now,
            modified_at: now
        }

        return response(true, requestId, { drive_mid: driveMid, version: version, object: item, storage_state: "committed" }, null)
    } catch (error) {
        if (typeof lapi.Error === "function") lapi.Error("LifeDrive upload_complete failed request_id=%s error=%s", requestId, String(error && error.message ? error.message : error))
        return response(false, requestId, null, { code: "lifedrive.upload.complete_failed", message_key: "error.upload.complete_failed", retryable: true, details: { stage: stage, cause: String(error && error.message ? error.message : error) } })
    } finally {
        closeFile(uploadId)
    }
})(request, args)
