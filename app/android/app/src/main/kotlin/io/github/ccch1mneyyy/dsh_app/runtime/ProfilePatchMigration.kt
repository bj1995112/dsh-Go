package io.github.ccch1mneyyy.dsh_app.runtime

import io.github.ccch1mneyyy.dsh_app.files.GuestFiles
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Strips legacy config keys that the bundled DSH rejects — 0.2.x keys `z.never()`-removed in
 * 0.3.0-rc.2 (or deprecated, such as `agent-loop.agents`) and the PTC execution-mode keys
 * 0.4.0-rc.1 narrowed to their former defaults — from user `cordis.patch.yml` layers before launch.
 *
 * In DSH 0.2.x, editing any volatile setting (such as `agent-loop.maxParallelToolCalls`)
 * persisted inherited non-volatile defaults (`agent-loop.agents: []`) into the profile patch.
 * Running this in the App before launch heals existing 1.9.0 installations without requiring
 * a runtime tarball rebuild.
 */
object ProfilePatchMigration {
    data class Result(val text: String, val removed: List<String>) {
        val changed: Boolean get() = removed.isNotEmpty()
    }

    // Keys removed (`z.never()`) or deprecated (`agent-loop.agents`) in DSH 0.3.0-rc.2 across
    // dsh-base / dsh-web-app rows, plus the PTC keys 0.4.0-rc.1 accepts only at their former
    // defaults (`executionMode: persistent-in-memory`, `scriptPersistence: false`,
    // `replScoped: true`): scoped-repl is the only mode, so a non-default value a 0.3 user
    // persisted would refuse startup, and stripping it lands on the same scoped-repl behavior.
    private val REMOVED_KEYS: Map<String, Set<String>> = mapOf(
        "agent-loop" to setOf("agents"),
        "tools" to setOf("mode", "maxParallelSubCalls"),
        "api-session-controller" to setOf("nativeOpen"),
        "ptc-runtime" to setOf("executionMode", "scriptPersistence", "replScoped"),
    )

    private val GUEST_PATCH_PATHS = listOf(
        "/root/.dsh/profiles/web/cordis.patch.yml",
        "/root/.dsh/cordis.patch.yml",
    )

    private val BLOCK_SCALAR = Regex("^[|>](?:[+-]?[1-9]?|[1-9][+-]?)(?:\\s+#.*)?$")

    /**
     * Migrates the user's web profile patch and home patch inside [rootfs] in place.
     * Returns the list of removed `<id>.<key>` entries across updated files.
     */
    fun migrate(rootfs: File): List<String> {
        val removed = ArrayList<String>()
        for (guestPath in GUEST_PATCH_PATHS) {
            val target = File(rootfs, guestPath.removePrefix("/"))
            val source = target.takeIf { it.isFile }
                ?: GuestFiles.resolve(rootfs, guestPath, PhoneStorage.GUEST_PATH)
                ?: continue
            val before = try {
                source.readText()
            } catch (_: Exception) {
                continue
            }
            val migrated = migrateText(before)
            if (!migrated.changed) continue
            try {
                SafeMode.writeAtomic(target, migrated.text)
                removed += migrated.removed
            } catch (_: Exception) {
                // Leave startup to DSH rather than aborting if the file is not writable.
            }
        }
        return removed
    }

    // The published @ccch1mneyyy/dsh-media 0.4.0 caps its @deepseek-ai/dsh-* peer ranges below
    // 0.4.0-0, so DSH 0.4.0-rc.1's compatibility check skips the installed bundle layer. The
    // plugin code itself runs on 0.4 (the in-repo 0.4.1 only widens the ranges), but that
    // release is not on npm, so heal the installed manifest in place before launch.
    private const val MEDIA_RANGE_SUFFIX = " || >=0.4.0-rc.1 <0.5.0-0"
    private const val MEDIA_RUNTIME_VERSION = "0.4.0-rc.1"

    // The media bundle has shipped under several scopes (official market, personal
    // scope fallback, unscoped); heal whichever name is actually installed.
    private fun isMediaPackage(name: String): Boolean =
        name == "dsh-media" || name.endsWith("/dsh-media") || name == "@dsh-go/media"

    /**
     * Widens every installed dsh-media manifest's DSH ranges for 0.4 and, as a second
     * belt, grants the exact-version exemption in each profile's compatibility.json
     * (the mechanism dsh-app-boot reads before loading bundles). Scans every profile
     * under the guest home rather than assuming `web`, and logs each outcome so a
     * device log shows exactly where healing stopped. Returns true when anything changed.
     */
    fun migrateMediaManifest(rootfs: File, log: (String) -> Unit = {}): Boolean {
        val profilesDir = File(rootfs, "root/.dsh/profiles")
        val profiles = profilesDir.listFiles()?.filter { it.isDirectory } ?: emptyList()
        if (profiles.isEmpty()) {
            log("[dsh-app] dsh-media heal: no profiles under ${profilesDir.path}")
            writeMediaHealStatus(rootfs, "not-installed", "no profiles")
            return false
        }
        var changed = false
        var found = false
        var failed = false
        for (profile in profiles) {
            val nodeModules = File(profile, "node_modules")
            val candidates = ArrayList<File>()
            nodeModules.listFiles()?.forEach { entry ->
                if (entry.name.startsWith("@")) {
                    entry.listFiles()?.forEach { scoped ->
                        if (isMediaPackage("${entry.name}/${scoped.name}")) {
                            candidates += File(scoped, "package.json")
                        }
                    }
                } else if (isMediaPackage(entry.name)) {
                    candidates += File(entry, "package.json")
                }
            }
            if (candidates.isEmpty()) {
                log("[dsh-app] dsh-media heal: not installed in profile ${profile.name}")
                continue
            }
            for (candidate in candidates) {
                val guestPath = "/root/.dsh/profiles/${profile.name}/node_modules/" +
                    candidate.parentFile!!.relativeTo(nodeModules).path + "/package.json"
                val source = candidate.takeIf { it.isFile }
                    ?: GuestFiles.resolve(rootfs, guestPath, PhoneStorage.GUEST_PATH)
                found = true
                if (source == null) {
                    failed = true
                    log("[dsh-app] dsh-media heal: cannot resolve $guestPath")
                    continue
                }
                val before = try {
                    source.readText()
                } catch (e: Exception) {
                    failed = true
                    log("[dsh-app] dsh-media heal: cannot read $guestPath: ${e.message}")
                    continue
                }
                val identity = mediaIdentity(before)
                if (identity == null) {
                    failed = true
                    log("[dsh-app] dsh-media heal: $guestPath is not a dsh-media manifest")
                    continue
                }
                val (name, version) = identity
                val migrated = migrateMediaManifestText(before)
                if (migrated == null) {
                    log("[dsh-app] dsh-media heal: $name@$version ranges already cover 0.4")
                } else {
                    try {
                        // canonicalFile follows the pnpm symlink so the real store file
                        // the loader reads is rewritten; fall back to a direct write
                        // when the atomic rename is refused (read-only store layout).
                        try {
                            SafeMode.writeAtomic(source.canonicalFile, migrated)
                        } catch (_: Exception) {
                            source.canonicalFile.writeText(migrated)
                        }
                        changed = true
                        log("[dsh-app] dsh-media heal: widened $name@$version ranges for 0.4")
                    } catch (e: Exception) {
                        failed = true
                        log("[dsh-app] dsh-media heal: cannot write $guestPath: ${e.message}")
                    }
                }
                if (grantMediaExemption(profile, name, version, log)) changed = true
            }
        }
        // The settings page reads this to tell "not installed" apart from
        // "installed but the heal could not fix it" (the bundle is skipped
        // either way, so the namespace alone cannot distinguish them).
        writeMediaHealStatus(
            rootfs,
            when {
                !found -> "not-installed"
                failed && !changed -> "failed"
                changed -> "healed"
                else -> "already-ok"
            },
            "found=$found changed=$changed failed=$failed",
        )
        return changed
    }

    private fun writeMediaHealStatus(rootfs: File, state: String, detail: String) {
        try {
            val dir = File(rootfs, "root/.dsh").apply { mkdirs() }
            val body = JSONObject()
                .put("state", state)
                .put("detail", detail)
                .put("at", System.currentTimeMillis())
                .toString() + "\n"
            SafeMode.writeAtomic(File(dir, "dsh-media-heal.json"), body)
        } catch (_: Exception) {
            // Status is diagnostic only; never block launch on it.
        }
    }

    /** name@version of a dsh-media manifest, or null for anything else. */
    fun mediaIdentity(text: String): Pair<String, String>? {
        val manifest = try {
            JSONObject(text)
        } catch (_: Exception) {
            return null
        }
        val name = manifest.optString("name")
        val version = manifest.optString("version")
        if (!isMediaPackage(name) || version.isEmpty()) return null
        return name to version
    }

    /**
     * Merges `name@version -> [0.4.0-rc.1]` into the profile's compatibility.json,
     * preserving other grants. A malformed existing file is left alone (the reader
     * ignores it wholesale, so rewriting would discard user content).
     */
    private fun grantMediaExemption(
        profile: File,
        name: String,
        version: String,
        log: (String) -> Unit,
    ): Boolean {
        val file = File(profile, "compatibility.json")
        val existing = if (file.isFile) {
            try {
                file.readText()
            } catch (e: Exception) {
                log("[dsh-app] dsh-media heal: cannot read compatibility.json: ${e.message}")
                return false
            }
        } else {
            null
        }
        val merged = mergeExemptionText(existing, "$name@$version", MEDIA_RUNTIME_VERSION)
        if (merged == null) {
            log("[dsh-app] dsh-media heal: exemption for $name@$version already present or file malformed")
            return false
        }
        return try {
            SafeMode.writeAtomic(file, merged)
            log("[dsh-app] dsh-media heal: granted $name@$version exemption for $MEDIA_RUNTIME_VERSION")
            true
        } catch (e: Exception) {
            log("[dsh-app] dsh-media heal: cannot write compatibility.json: ${e.message}")
            false
        }
    }

    /** Pure compatibility.json merge; null when already granted or existing text is malformed. */
    fun mergeExemptionText(existing: String?, key: String, runtimeVersion: String): String? {
        val root = if (existing.isNullOrBlank()) {
            JSONObject()
        } else {
            try {
                JSONObject(existing)
            } catch (_: Exception) {
                return null
            }
        }
        // A non-array value under our key is malformed; leave the file alone
        // rather than discarding whatever the user had there.
        if (root.has(key) && root.optJSONArray(key) == null) return null
        val versions = root.optJSONArray(key) ?: JSONArray()
        for (i in 0 until versions.length()) {
            if (versions.optString(i) == runtimeVersion) return null
        }
        versions.put(runtimeVersion)
        root.put(key, versions)
        return root.toString(2).replace("\\/", "/") + "\n"
    }

    /** Pure manifest rewrite; null when [text] is not an unmigrated dsh-media manifest. */
    fun migrateMediaManifestText(text: String): String? {
        val manifest = try {
            JSONObject(text)
        } catch (_: Exception) {
            return null
        }
        if (!isMediaPackage(manifest.optString("name"))) return null
        var changed = false
        // engines.dsh, when present, decides alone in the compatibility check and
        // peerDependencies are ignored, so it must be widened too.
        manifest.optJSONObject("engines")?.let { engines ->
            val range = engines.optString("dsh")
            if (range.isNotEmpty() && ">=0.4.0-rc.1" !in range) {
                engines.put("dsh", range + MEDIA_RANGE_SUFFIX)
                changed = true
            }
        }
        for (field in listOf("peerDependencies", "dependencies")) {
            val deps = manifest.optJSONObject(field) ?: continue
            // Snapshot the keys: values are rewritten in place below, and
            // mutating a JSONObject while iterating its live key iterator is
            // only safe by accident of the backing map's implementation.
            for (name in deps.keys().asSequence().toList()) {
                if (name != "@deepseek-ai/dsh" && !name.startsWith("@deepseek-ai/dsh-")) continue
                val range = deps.optString(name)
                if (range.isEmpty() || ">=0.4.0-rc.1" in range) continue
                deps.put(name, range + MEDIA_RANGE_SUFFIX)
                changed = true
            }
        }
        if (!changed) return null
        return manifest.toString(2).replace("\\/", "/") + "\n"
    }

    /** Pure migration over one `cordis.patch.yml` document, preserving comments and `!!js` tags. */
    fun migrateText(text: String): Result {
        if (REMOVED_KEYS.keys.none { it in text }) return Result(text, emptyList())
        if (text.trimStart().startsWith("[")) {
            migrateJson(text)?.let { return it }
        }
        return migrateBlockYaml(text)
    }

    private fun migrateJson(text: String): Result? {
        val array = try {
            JSONArray(text)
        } catch (_: Exception) {
            return null
        }
        val removed = ArrayList<String>()
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            if (item.has("insert")) continue
            val id = item.optString("id", "")
            val drop = REMOVED_KEYS[id] ?: continue
            val config = item.optJSONObject("config") ?: continue
            var rowChanged = false
            for (key in drop) {
                if (config.has(key)) {
                    config.remove(key)
                    removed += "$id.$key"
                    rowChanged = true
                }
            }
            if (rowChanged && config.length() == 0) item.remove("config")
        }
        if (removed.isEmpty()) return Result(text, emptyList())
        val eol = if ("\r\n" in text) "\r\n" else "\n"
        val out = array.toString(2).replace("\\/", "/").replace("\n", eol) +
            if (text.endsWith("\n")) eol else ""
        return Result(out, removed)
    }

    private fun migrateBlockYaml(text: String): Result {
        val eol = if ("\r\n" in text) "\r\n" else "\n"
        val trailingNewline = text.endsWith("\n")
        val raw = text.split("\n").map { it.removeSuffix("\r") }
        val lines = if (trailingNewline && raw.isNotEmpty() && raw.last().isEmpty()) raw.dropLast(1) else raw

        val firstItem = lines.indexOfFirst { line ->
            val t = line.trim()
            t.isNotEmpty() && !t.startsWith("#") && t != "---"
        }
        if (firstItem < 0) return Result(text, emptyList())
        val firstTrimmed = lines[firstItem].trimStart()
        if (firstTrimmed != "-" && !firstTrimmed.startsWith("- ")) return Result(text, emptyList())
        val seqIndent = indentOf(lines[firstItem])

        // Split into top-level sequence item line ranges, ignoring lines inside block scalars.
        val items = ArrayList<IntRange>()
        var itemStart = firstItem
        var blockScalarIndent: Int? = null
        for (i in firstItem until lines.size) {
            val line = lines[i]
            if (line.isBlank()) continue
            val ind = indentOf(line)
            val trimmed = line.trimStart()
            if (blockScalarIndent != null) {
                if (ind > blockScalarIndent) continue
                blockScalarIndent = null
            }
            if (i > firstItem && ind == seqIndent && (trimmed == "-" || trimmed.startsWith("- "))) {
                items += itemStart until i
                itemStart = i
            } else if (i > firstItem && ind < seqIndent && !trimmed.startsWith("#")) {
                items += itemStart until i
                itemStart = -1
                break
            }
            val scalarAnchor = blockScalarAnchor(line, ind)
            if (scalarAnchor != null) blockScalarIndent = scalarAnchor
        }
        if (itemStart >= 0) items += itemStart until lines.size

        val deleteLines = BooleanArray(lines.size)
        val replacements = HashMap<Int, String>()
        val removed = ArrayList<String>()

        for (itemRange in items) {
            processItem(lines, itemRange, seqIndent, deleteLines, replacements, removed)
        }
        if (removed.isEmpty()) return Result(text, emptyList())

        val out = buildString {
            var first = true
            for (i in lines.indices) {
                if (deleteLines[i]) continue
                if (!first) append(eol)
                append(replacements[i] ?: lines[i])
                first = false
            }
            if (trailingNewline && !first) append(eol)
        }
        return Result(out, removed)
    }

    private fun processItem(
        lines: List<String>,
        itemRange: IntRange,
        seqIndent: Int,
        deleteLines: BooleanArray,
        replacements: MutableMap<Int, String>,
        removed: MutableList<String>,
    ) {
        val start = itemRange.first
        val endExclusive = itemRange.last + 1
        val afterDash = lines[start].substring(seqIndent + 1)
        val inlineStart = afterDash.indexOfFirst { it != ' ' }
        val hasInline = inlineStart >= 0 && !afterDash.substring(inlineStart).startsWith("#")
        val keyIndent: Int = if (hasInline) {
            seqIndent + 1 + inlineStart
        } else {
            val nextContent = (start + 1 until endExclusive).firstOrNull { !isBlankOrComment(lines[it]) } ?: return
            val ind = indentOf(lines[nextContent])
            if (ind <= seqIndent) return
            ind
        }

        var rowId: String? = null
        var hasInsert = false
        var configLine = -1
        var configRest = ""
        var configOnDash = false
        var blockScalarIndent: Int? = null

        for (i in start until endExclusive) {
            val line = lines[i]
            if (line.isBlank()) continue
            val isDash = i == start && hasInline
            val ind = if (isDash) keyIndent else indentOf(line)
            if (blockScalarIndent != null) {
                if (ind > blockScalarIndent) continue
                blockScalarIndent = null
            }
            if (i == start && !hasInline) continue
            if (ind == keyIndent && !line.substring(ind).startsWith("#")) {
                val parsed = parseMappingLine(line.substring(ind))
                if (parsed != null) {
                    val (rawKey, rest) = parsed
                    val key = unquote(rawKey)
                    when (key) {
                        "insert" -> hasInsert = true
                        "id" -> rowId = unquote(stripComment(rest))
                        "config" -> {
                            configLine = i
                            configRest = rest
                            configOnDash = isDash
                        }
                    }
                    if (BLOCK_SCALAR.matches(rest.trim())) blockScalarIndent = ind
                }
            } else {
                val scalarAnchor = blockScalarAnchor(line, ind)
                if (scalarAnchor != null) blockScalarIndent = scalarAnchor
            }
        }

        if (hasInsert || rowId == null || configLine < 0) return
        val drop = REMOVED_KEYS[rowId] ?: return

        val restValue = stripComment(configRest).trim()
        if (restValue.isEmpty()) {
            stripBlockConfig(lines, configLine, endExclusive, keyIndent, seqIndent, configOnDash, rowId, drop, deleteLines, replacements, removed)
        } else if (restValue.startsWith("{") && restValue.endsWith("}")) {
            stripFlowConfig(lines, configLine, seqIndent, configOnDash, rowId, drop, deleteLines, replacements, removed)
        }
    }

    private fun stripBlockConfig(
        lines: List<String>,
        configLine: Int,
        itemEnd: Int,
        keyIndent: Int,
        seqIndent: Int,
        configOnDash: Boolean,
        rowId: String,
        drop: Set<String>,
        deleteLines: BooleanArray,
        replacements: MutableMap<Int, String>,
        removed: MutableList<String>,
    ) {
        var configEnd = itemEnd
        var blockScalarIndent: Int? = null
        for (i in configLine + 1 until itemEnd) {
            val line = lines[i]
            if (line.isBlank()) continue
            val ind = indentOf(line)
            if (blockScalarIndent != null) {
                if (ind > blockScalarIndent) continue
                blockScalarIndent = null
            }
            if (ind <= keyIndent && !line.substring(ind).startsWith("#")) {
                configEnd = i
                break
            }
            val scalarAnchor = blockScalarAnchor(line, ind)
            if (scalarAnchor != null) blockScalarIndent = scalarAnchor
        }

        val firstChild = (configLine + 1 until configEnd).firstOrNull { !isBlankOrComment(lines[it]) } ?: return
        val childIndent = indentOf(lines[firstChild])
        if (childIndent <= keyIndent) return

        // Find all direct child keys of `config:` at childIndent.
        val childStarts = ArrayList<Pair<Int, String>>()
        blockScalarIndent = null
        for (i in configLine + 1 until configEnd) {
            val line = lines[i]
            if (line.isBlank()) continue
            val ind = indentOf(line)
            if (blockScalarIndent != null) {
                if (ind > blockScalarIndent) continue
                blockScalarIndent = null
            }
            val content = line.substring(ind)
            if (ind == childIndent && !content.startsWith("#") && content != "-" && !content.startsWith("- ")) {
                val parsed = parseMappingLine(content)
                if (parsed != null) {
                    childStarts += i to unquote(parsed.first)
                    if (BLOCK_SCALAR.matches(parsed.second.trim())) blockScalarIndent = ind
                }
            }
        }

        var configModified = false
        for (idx in childStarts.indices) {
            val (startLine, key) = childStarts[idx]
            if (key !in drop) continue
            val limit = if (idx + 1 < childStarts.size) childStarts[idx + 1].first else configEnd
            var removeEnd = startLine + 1
            val parsed = parseMappingLine(lines[startLine].substring(childIndent))
            val inlineValue = parsed?.let { stripComment(it.second).trim() } ?: ""
            if (inlineValue.startsWith("&")) continue
            val isBlockScalar = parsed != null && BLOCK_SCALAR.matches(parsed.second.trim())
            for (j in startLine + 1 until limit) {
                val line = lines[j]
                if (line.isBlank()) continue
                val ind = indentOf(line)
                val content = line.substring(ind)
                if (isBlockScalar) {
                    if (ind > childIndent) removeEnd = j + 1 else break
                } else if (ind > childIndent) {
                    removeEnd = j + 1
                } else if (inlineValue.isEmpty() && ind == childIndent && (content == "-" || content.startsWith("- "))) {
                    removeEnd = j + 1
                } else if (!content.startsWith("#")) {
                    break
                }
            }
            for (j in startLine until removeEnd) deleteLines[j] = true
            removed += "$rowId.$key"
            configModified = true
        }

        if (!configModified) return
        val anyRemaining = (configLine + 1 until configEnd).any { !deleteLines[it] && !isBlankOrComment(lines[it]) }
        if (!anyRemaining) {
            if (!configOnDash) deleteLines[configLine] = true
            else replacements[configLine] = " ".repeat(seqIndent) + "-"
        }
    }

    private fun stripFlowConfig(
        lines: List<String>,
        configLine: Int,
        seqIndent: Int,
        configOnDash: Boolean,
        rowId: String,
        drop: Set<String>,
        deleteLines: BooleanArray,
        replacements: MutableMap<Int, String>,
        removed: MutableList<String>,
    ) {
        val line = lines[configLine]
        val open = line.indexOf('{')
        val close = findMatchingBrace(line, open)
        if (open < 0 || close < 0) return
        val inner = line.substring(open + 1, close)
        if ("!!js" in inner || '&' in inner || '*' in inner) return
        val entries = splitFlowEntries(inner) ?: return
        val kept = ArrayList<String>(entries.size)
        var modified = false
        for (entry in entries) {
            val colon = findTopLevelColon(entry)
            if (colon < 0) return // Not a simple flow map; bail out safely.
            val key = unquote(entry.substring(0, colon).trim())
            if (key in drop) {
                removed += "$rowId.$key"
                modified = true
            } else {
                kept += entry.trim()
            }
        }
        if (!modified) return
        if (kept.isEmpty()) {
            if (!configOnDash) deleteLines[configLine] = true
            else replacements[configLine] = " ".repeat(seqIndent) + "-"
        } else {
            val prefix = line.substring(0, open + 1)
            val suffix = line.substring(close)
            replacements[configLine] = "$prefix ${kept.joinToString(", ")} $suffix"
        }
    }

    private fun indentOf(line: String): Int {
        var n = 0
        while (n < line.length && line[n] == ' ') n++
        return n
    }

    private fun isBlankOrComment(line: String): Boolean {
        val t = line.trimStart()
        return t.isEmpty() || t.startsWith("#")
    }

    private fun blockScalarAnchor(line: String, ind: Int): Int? {
        val trimmed = line.substring(ind)
        if (trimmed.startsWith("#")) return null
        val content: String
        val anchor: Int
        if (trimmed.startsWith("- ")) {
            val offset = trimmed.indexOfFirst { it != '-' && it != ' ' }
            if (offset < 0) return null
            content = trimmed.substring(offset)
            anchor = ind + offset
        } else {
            content = trimmed
            anchor = ind
        }
        val parsed = parseMappingLine(content) ?: return null
        return if (BLOCK_SCALAR.matches(parsed.second.trim())) anchor else null
    }

    private fun parseMappingLine(content: String): Pair<String, String>? {
        if (content.isEmpty() || content.startsWith("#")) return null
        val colon = findMappingColon(content)
        if (colon <= 0) return null
        return content.substring(0, colon).trim() to content.substring(colon + 1)
    }

    private fun findMappingColon(s: String): Int {
        var quote: Char? = null
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (quote != null) {
                if (c == '\\' && quote == '"' && i + 1 < s.length) { i += 2; continue }
                if (c == quote) quote = null
            } else {
                when (c) {
                    '\'', '"' -> quote = c
                    '#' -> if (i == 0 || s[i - 1] == ' ') return -1
                    ':' -> if (i + 1 == s.length || s[i + 1] == ' ' || s[i + 1] == '\t') return i
                }
            }
            i++
        }
        return -1
    }

    private fun stripComment(s: String): String {
        var quote: Char? = null
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (quote != null) {
                if (c == '\\' && quote == '"' && i + 1 < s.length) { i += 2; continue }
                if (c == quote) quote = null
            } else {
                when (c) {
                    '\'', '"' -> quote = c
                    '#' -> if (i == 0 || s[i - 1] == ' ' || s[i - 1] == '\t') return s.substring(0, i)
                }
            }
            i++
        }
        return s
    }

    private fun unquote(s: String): String {
        val t = s.trim()
        if (t.length >= 2 && ((t.startsWith('"') && t.endsWith('"')) || (t.startsWith('\'') && t.endsWith('\'')))) {
            return t.substring(1, t.length - 1)
        }
        return t
    }

    private fun findMatchingBrace(s: String, open: Int): Int {
        if (open < 0) return -1
        var depth = 0
        var quote: Char? = null
        var i = open
        while (i < s.length) {
            val c = s[i]
            if (quote != null) {
                if (c == '\\' && quote == '"' && i + 1 < s.length) { i += 2; continue }
                if (c == quote) quote = null
            } else {
                when (c) {
                    '\'', '"' -> quote = c
                    '{' -> depth++
                    '}' -> if (--depth == 0) return i
                }
            }
            i++
        }
        return -1
    }

    private fun splitFlowEntries(inner: String): List<String>? {
        val out = ArrayList<String>()
        var brace = 0
        var bracket = 0
        var quote: Char? = null
        var start = 0
        var i = 0
        while (i < inner.length) {
            val c = inner[i]
            if (quote != null) {
                if (c == '\\' && quote == '"' && i + 1 < inner.length) { i += 2; continue }
                if (c == quote) quote = null
            } else {
                when (c) {
                    '\'', '"' -> quote = c
                    '{' -> brace++
                    '}' -> if (--brace < 0) return null
                    '[' -> bracket++
                    ']' -> if (--bracket < 0) return null
                    ',' -> if (brace == 0 && bracket == 0) {
                        val part = inner.substring(start, i).trim()
                        if (part.isNotEmpty()) out += part
                        start = i + 1
                    }
                }
            }
            i++
        }
        if (quote != null || brace != 0 || bracket != 0) return null
        val tail = inner.substring(start).trim()
        if (tail.isNotEmpty()) out += tail
        return out
    }

    private fun findTopLevelColon(entry: String): Int {
        var brace = 0
        var bracket = 0
        var quote: Char? = null
        var i = 0
        while (i < entry.length) {
            val c = entry[i]
            if (quote != null) {
                if (c == '\\' && quote == '"' && i + 1 < entry.length) { i += 2; continue }
                if (c == quote) quote = null
            } else {
                when (c) {
                    '\'', '"' -> quote = c
                    '{' -> brace++
                    '}' -> brace--
                    '[' -> bracket++
                    ']' -> bracket--
                    ':' -> if (brace == 0 && bracket == 0) return i
                }
            }
            i++
        }
        return -1
    }
}
