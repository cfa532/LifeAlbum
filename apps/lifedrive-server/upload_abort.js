((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function closeFile(handle) { if (handle) { try { if (typeof lapi.MFClose === "function") lapi.MFClose(handle); else lapi.MMClose(handle) } catch (_) {} } }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = typeof safeRequest.request_id === "string" ? safeRequest.request_id : "req_" + Date.now()
    const uploadId = typeof safeRequest.upload_id === "string" ? safeRequest.upload_id : ""

    try {
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "file", resource_id: "lifeDrive", compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        closeFile(uploadId)
        return response(true, requestId, { upload_id: uploadId, state: "aborted" }, null)
    } catch (_) {
        return response(false, requestId, null, { code: "lifedrive.upload.abort_failed", message_key: "error.upload.abort_failed", retryable: false })
    }
})(request, args)
