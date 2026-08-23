((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    const TRASH_ROOT = "/.lifedrive-trash"
    function url(mid, path) { return "mm://" + mid + ":last" + path }
    function requestIdOf(value) { return value && typeof value.request_id === "string" && value.request_id.length <= 128 ? value.request_id : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000) }
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function valueOf(entry, upper, lower, fallback) { if (entry && entry[upper] !== undefined) return entry[upper]; if (entry && entry[lower] !== undefined) return entry[lower]; return fallback }
    function baseName(path) { return path.slice(path.lastIndexOf("/") + 1) }
    function kindOf(name, isDirectory) {
        if (isDirectory) return "folder"
        const extension = name.toLowerCase().split(".").pop()
        if (["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff"].includes(extension)) return "image"
        if (["mp4", "mov", "m4v", "webm", "mkv", "avi"].includes(extension)) return "video"
        if (["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"].includes(extension)) return "audio"
        if (extension === "pdf") return "pdf"
        return "file"
    }
    function mediaTypeOf(name, kind) {
        const extension = name.toLowerCase().split(".").pop()
        const known = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", heic: "image/heic", heif: "image/heif", avif: "image/avif", mp4: "video/mp4", mov: "video/quicktime", m4v: "video/x-m4v", webm: "video/webm", mp3: "audio/mpeg", m4a: "audio/mp4", aac: "audio/aac", wav: "audio/wav", flac: "audio/flac", ogg: "audio/ogg", opus: "audio/opus", pdf: "application/pdf", txt: "text/plain" }
        return kind === "folder" ? "inode/directory" : (known[extension] || "application/octet-stream")
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    try {
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "view", resource_kind: "drive", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened
        const authSid = lapi.BELoginAsAuthor()
        let entries = []
        try { entries = lapi.FilesLs(authSid, url(opened.data.drive_mid, TRASH_ROOT)) || [] } catch (_) {}
        const objects = []
        for (let index = 0; index < entries.length; index += 1) {
            const entry = entries[index]
            const encoded = String(valueOf(entry, "Name", "name", ""))
            let originalPath = ""
            try { originalPath = decodeURIComponent(encoded) } catch (_) { continue }
            if (!originalPath || originalPath.charAt(0) !== "/" || originalPath.indexOf("\0") >= 0) continue
            const type = Number(valueOf(entry, "Type", "type", -1))
            const isDirectory = type === 1 || type === 5
            const name = baseName(originalPath)
            const kind = kindOf(name, isDirectory)
            objects.push({
                object_id: originalPath,
                path: originalPath,
                original_path: originalPath,
                trash_path: TRASH_ROOT + "/" + encoded,
                kind: kind,
                display_name: name,
                parent_id: "root",
                parent_path: "root",
                media_type: mediaTypeOf(name, kind),
                plaintext_size: isDirectory ? 0 : Number(valueOf(entry, "Size", "size", 0)) || 0,
                created_at: null,
                modified_at: null
            })
        }
        return response(true, requestId, { drive_mid: opened.data.drive_mid, objects: objects }, null)
    } catch (error) {
        return response(false, requestId, null, { code: "lifedrive.trash.list_failed", message_key: "error.trash.list_failed", retryable: true })
    }
})(request, args)
