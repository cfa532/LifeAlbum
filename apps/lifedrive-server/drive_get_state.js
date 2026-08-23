((request, args) => {
    "use strict"

    const API_VERSION = "v1"

    function requestIdOf(value) {
        if (value && typeof value.request_id === "string" && value.request_id.length > 0 && value.request_id.length <= 128) {
            return value.request_id
        }
        return "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000)
    }

    function response(success, requestId, data, error) {
        const result = {
            success: success,
            api_version: API_VERSION,
            request_id: requestId,
            server_time: new Date().toISOString()
        }
        if (success) {
            result.data = data
        } else {
            result.error = error
        }
        return result
    }

    function isValidMid(value) {
        return typeof value === "string" && value.length >= 8 && value.length <= 256 && /^[A-Za-z0-9_-]+$/.test(value)
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const requestedVersion = safeRequest.api_version || safeRequest.version || API_VERSION

    if (requestedVersion !== API_VERSION) {
        return response(false, requestId, null, {
            code: "lifedrive.api.unsupported_version",
            message_key: "error.api.unsupported_version",
            retryable: false,
            details: { supported_versions: [API_VERSION] }
        })
    }

    const driveMid = safeRequest.drive_mid
    if (!isValidMid(driveMid)) {
        return response(false, requestId, null, {
            code: "lifedrive.request.invalid_drive_mid",
            message_key: "error.request.invalid_drive_mid",
            retryable: false
        })
    }

    try {
        if (typeof lapi === "undefined" || !lapi || typeof lapi.RunMApp !== "function" || typeof lapi.GetVar !== "function") {
            return response(false, requestId, null, {
                code: "lifedrive.server.required_api_unavailable",
                message_key: "error.server.required_api_unavailable",
                retryable: false
            })
        }

        const accessResult = lapi.RunMApp("access_check", {
            aid: safeRequest.aid,
            ver: "last",
            api_version: API_VERSION,
            request_id: requestId,
            action: "view",
            resource_kind: "drive",
            resource_id: "lifeDrive",
            compatibility_grant: safeRequest.compatibility_grant
        }, [])

        if (!accessResult || accessResult.success !== true || !accessResult.data || accessResult.data.allowed !== true) {
            return response(false, requestId, null, {
                code: accessResult && accessResult.data && accessResult.data.reason_code
                    ? accessResult.data.reason_code
                    : "lifedrive.security.permission_denied",
                message_key: "error.security.permission_denied",
                retryable: false
            })
        }

        const info = lapi.GetVar("", "mminfo", driveMid)
        const versions = lapi.GetVar("", "mmversions", driveMid)

        return response(true, requestId, {
            drive_mid: driveMid,
            storage_type: "file",
            mimei_info: info,
            versions: versions
        }, null)
    } catch (error) {
        if (typeof lapi !== "undefined" && lapi && typeof lapi.Error === "function") {
            lapi.Error("LifeDrive drive_get_state failed: request_id=%s drive_mid=%s error=%s", requestId, driveMid, String(error && error.message ? error.message : error))
        }
        return response(false, requestId, null, {
            code: "lifedrive.drive.state_unavailable",
            message_key: "error.drive.state_unavailable",
            retryable: true
        })
    }
})(request, args)
