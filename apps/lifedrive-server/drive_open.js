((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_EXT = "lifedrive.app-drive/v1"
    const DRIVE_MARK = "lifeDrive"
    const DRIVE_WORK_ROOT = "/appDrive"
    const FILE_TYPE = 1
    const DRIVE_RIGHT = 0x07276704

    function mimeiUrl(mid, version, path) {
        return "mm://" + mid + ":" + version + (path.charAt(0) === "/" ? path : "/" + path)
    }

    function ensureFileRoot(authSid, driveMid) {
        const root = mimeiUrl(driveMid, "last", "/")
        try {
            lapi.FilesStat(authSid, root)
            return false
        } catch (_) {
            try { lapi.FilesMkdir(authSid, DRIVE_WORK_ROOT, false) }
            catch (error) {
                try { lapi.FilesStat(authSid, DRIVE_WORK_ROOT) }
                catch (_) { throw error }
            }
            const rootCid = lapi.FilesFlush(authSid, DRIVE_WORK_ROOT)
            lapi.MFSetCid(authSid, driveMid, rootCid)
            lapi.FilesStat(authSid, root)
            return true
        }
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

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const appId = typeof safeRequest.aid === "string" && safeRequest.aid.length > 0 && safeRequest.aid.length <= 128
        ? safeRequest.aid
        : ""

    if ((safeRequest.api_version || API_VERSION) !== API_VERSION) {
        return response(false, requestId, null, { code: "lifedrive.api.unsupported_version", message_key: "error.api.unsupported_version", retryable: false })
    }

    if (!appId) {
        return response(false, requestId, null, { code: "lifedrive.request.missing_app_id", message_key: "error.request.missing_app_id", retryable: false })
    }

    try {
        const access = lapi.RunMApp("access_check", {
            aid: safeRequest.aid,
            ver: "last",
            api_version: API_VERSION,
            request_id: requestId,
            action: "modify",
            resource_kind: "drive",
            resource_id: DRIVE_MARK,
            sid: safeRequest.sid
        }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) {
            return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        }

        const authSid = lapi.BELoginAsAuthor()
        const driveMid = lapi.MMCreate(authSid, appId, DRIVE_EXT, DRIVE_MARK, FILE_TYPE, DRIVE_RIGHT)
        const initialized = ensureFileRoot(authSid, driveMid)

        return response(true, requestId, {
            drive_id: DRIVE_MARK,
            drive_mid: driveMid,
            root_path: "/",
            work_root: DRIVE_WORK_ROOT,
            initialized: initialized,
            storage_type: "file",
            storage_model: "direct-filesystem/v1",
            security_mode: "leither-native/v1"
        }, null)
    } catch (error) {
        if (typeof lapi.Error === "function") lapi.Error("LifeDrive drive_open failed request_id=%s error=%s", requestId, String(error && error.message ? error.message : error))
        return response(false, requestId, null, { code: "lifedrive.drive.open_failed", message_key: "error.drive.open_failed", retryable: true })
    }
})(request, args)
