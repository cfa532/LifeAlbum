((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    const MAX_ITEMS = 10000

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

    function normalizePath(value) {
        if (value === undefined || value === null || value === "" || value === "root") return "/"
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }

    function joinPath(parent, name) {
        return (parent === "/" ? "" : parent) + "/" + name
    }

    function parentPath(path) {
        const index = path.lastIndexOf("/")
        return index <= 0 ? "root" : path.slice(0, index)
    }

    function valueOf(entry, upper, lower, fallback) {
        if (entry && entry[upper] !== undefined) return entry[upper]
        if (entry && entry[lower] !== undefined) return entry[lower]
        return fallback
    }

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
        const known = {
            jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", heic: "image/heic", heif: "image/heif", avif: "image/avif",
            mp4: "video/mp4", mov: "video/quicktime", m4v: "video/x-m4v", webm: "video/webm",
            mp3: "audio/mpeg", m4a: "audio/mp4", aac: "audio/aac", wav: "audio/wav", flac: "audio/flac", ogg: "audio/ogg", opus: "audio/opus",
            pdf: "application/pdf", txt: "text/plain", json: "application/json"
        }
        return kind === "folder" ? "inode/directory" : (known[extension] || "application/octet-stream")
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)

    try {
        const rootPath = normalizePath(safeRequest.path)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "view", resource_kind: "drive", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) {
            return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        }

        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened

        const authSid = lapi.BELoginAsAuthor()
        const objects = []
        const pending = [rootPath]

        while (pending.length && objects.length < MAX_ITEMS) {
            const directory = pending.shift()
            let entries = []
            try { entries = lapi.FilesLs(authSid, mimeiUrl(opened.data.drive_mid, "last", directory)) || [] }
            catch (error) {
                if (directory === rootPath && rootPath !== "/") throw error
                continue
            }

            for (let index = 0; index < entries.length && objects.length < MAX_ITEMS; index += 1) {
                const entry = entries[index]
                const name = String(valueOf(entry, "Name", "name", ""))
                if (!name || (directory === "/" && name === ".lifedrive-trash")) continue
                const type = Number(valueOf(entry, "Type", "type", -1))
                const isDirectory = type === 1 || type === 5
                const path = joinPath(directory, name)
                const kind = kindOf(name, isDirectory)
                objects.push({
                    object_id: path,
                    path: path,
                    kind: kind,
                    display_name: name,
                    parent_id: parentPath(path),
                    parent_path: parentPath(path),
                    media_type: mediaTypeOf(name, kind),
                    plaintext_size: isDirectory ? 0 : Number(valueOf(entry, "Size", "size", 0)) || 0,
                    content_id: String(valueOf(entry, "Hash", "hash", "")),
                    created_at: null,
                    modified_at: null
                })
                if (isDirectory) pending.push(path)
            }
        }

        return response(true, requestId, {
            drive_id: DRIVE_ID,
            drive_mid: opened.data.drive_mid,
            root_path: rootPath,
            storage_type: "file",
            storage_model: "direct-filesystem/v1",
            objects: objects,
            truncated: pending.length > 0
        }, null)
    } catch (error) {
        if (typeof lapi.Error === "function") lapi.Error("LifeDrive drive_list failed request_id=%s error=%s", requestId, String(error && error.message ? error.message : error))
        return response(false, requestId, null, { code: "lifedrive.drive.list_failed", message_key: "error.drive.list_failed", retryable: true })
    }
})(request, args)
