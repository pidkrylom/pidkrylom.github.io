package ua.pidkrylom

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Виклики функцій бази Supabase (див. supabase/schema.sql). */
object Api {
    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build()
    private val jsonType = "application/json; charset=utf-8".toMediaType()

    private fun rpc(fn: String, body: JSONObject): JSONObject {
        val key = BuildConfig.SUPABASE_ANON_KEY
        val request = Request.Builder()
            .url("${BuildConfig.SUPABASE_URL}/rest/v1/rpc/$fn")
            // Новий ключ sb_publishable_ передається лише в заголовку apikey
            .header("apikey", key)
            .post(body.toString().toRequestBody(jsonType))
            .build()
        client.newCall(request).execute().use { response ->
            val text = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw IOException("HTTP ${response.code}: $text")
            return JSONObject(text)
        }
    }

    fun register(name: String, device: String): JSONObject =
        rpc("child_register", JSONObject().put("p_name", name).put("p_device", device))

    fun poll(token: String): JSONObject =
        rpc("child_poll", JSONObject().put("p_token", token))

    fun report(token: String, usageTodayMin: Int, apps: JSONArray, protectionOk: Boolean, battery: Int, charging: Boolean): JSONObject =
        rpc(
            "child_report",
            JSONObject()
                .put("p_token", token)
                .put("p_usage_today", usageTodayMin)
                .put("p_apps", apps)
                .put("p_protection_ok", protectionOk)
                .put("p_battery", battery)
                .put("p_charging", charging)
        )

    fun login(email: String, password: String, device: String): JSONObject =
        rpc(
            "child_login",
            JSONObject().put("p_email", email).put("p_password", password).put("p_device", device)
        )

    /** «Спитати в повідомленні» про новий додаток */
    fun ask(token: String, pkg: String, message: String): JSONObject =
        rpc("child_ask", JSONObject().put("p_token", token).put("p_package", pkg).put("p_message", message))

    /** Код від батьків для нового додатку */
    fun redeem(token: String, pkg: String, code: String): JSONObject =
        rpc("child_redeem", JSONObject().put("p_token", token).put("p_package", pkg).put("p_code", code))

    fun requestRemoval(token: String): JSONObject =
        rpc("child_request_removal", JSONObject().put("p_token", token))

    fun confirmRemoval(token: String, code: String): JSONObject =
        rpc("child_confirm_removal", JSONObject().put("p_token", token).put("p_code", code))

    /** Попросити ще часу: pkg = null — для всього телефону */
    fun requestTime(token: String, pkg: String?, label: String, minutes: Int, message: String): JSONObject =
        rpc("child_request_time", JSONObject().put("p_token", token).put("p_package", pkg ?: JSONObject.NULL)
            .put("p_label", label).put("p_minutes", minutes).put("p_message", message))

    /** Попросити дозволу встановити новий додаток */
    fun requestStore(token: String, name: String, message: String, pkg: String?): JSONObject =
        rpc("child_request_store", JSONObject().put("p_token", token).put("p_name", name).put("p_message", message)
            .put("p_package", pkg ?: JSONObject.NULL))

    /** «Ні, це не мій тато/мама» — від'єднатися й отримати новий код */
    fun rejectParent(token: String): JSONObject =
        rpc("child_reject_parent", JSONObject().put("p_token", token))

    /** Код батьків одразу дає дозвіл: kind = "time" або "store" */
    fun pinGrant(token: String, kind: String, pkg: String?, label: String, minutes: Int?, pin: String): JSONObject =
        rpc("child_pin_grant", JSONObject().put("p_token", token).put("p_kind", kind)
            .put("p_package", pkg ?: JSONObject.NULL).put("p_label", label)
            .put("p_minutes", minutes ?: JSONObject.NULL).put("p_pin", pin))

    /** Дитина натиснула «Виконав(ла)» на завданні */
    fun taskDone(token: String, id: Long): JSONObject =
        rpc("child_task_done", JSONObject().put("p_token", token).put("p_id", id))
}
