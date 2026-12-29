package io.github.ccch1mneyyy.dsh_app.runtime

import android.content.Context
import io.github.ccch1mneyyy.dsh_app.BuildConfig
import java.io.File

/** Local engine only. A network listener requires a separate action in the app. */
internal object NekoGuest {
    private const val DIR = "/opt/dsh-app/nt"
    private const val WEB = "/usr/local/bin/dsh web "

    fun attach(context: Context, root: File, arg: String): String {
        if (!BuildConfig.AOI_BUILD || !arg.contains(WEB) || arg.contains("--profile")) return arg
        return try {
            val dir = File(root, DIR.drop(1))
            for (file in listOf(
                "package.json", "guest.mjs", "sdk.mjs", "bridge/harness.mjs",
                "bridge/lending.mjs", "bridge/network.mjs", "bridge/settings-client.js"
            )) {
                val dest = File(dir, file)
                dest.parentFile?.mkdirs()
                context.assets.open("neko/$file").use { input -> dest.outputStream().use { input.copyTo(it) } }
            }
            File(dir, "cordis.patch.yml").writeText("- insert:\n    - id: neko-guest\n      name: ./guest.mjs\n")
            arg.replaceFirst(WEB, "$WEB--patch $DIR/cordis.patch.yml ")
        } catch (_: java.io.IOException) {
            arg
        }
    }
}
