package com.example.kyra

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Captures the active window into the exact XML-like format the Kyra model was
 * trained on (see kyra-backend/sample_data.jsonl) and executes backend actions
 * against that snapshot:
 *
 *   <button id="0" clickable="true"></button>
 *   <node id="1">Settings</node>
 *   <node id="2" res="labelView">STANDARD BANK ID</node>
 *
 * Backend schema v1 (kyra-backend/app/schemas.py) is CLICK-only, so TYPE /
 * SCROLL / BACK are rejected here rather than guessed.
 */
class KyraAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: KyraAccessibilityService? = null

        // shortcut: cap tree size so a busy screen can't blow the model's 4096-token
        // context; raise once tree pruning is smarter.
        private const val MAX_NODES = 300
    }

    // Snapshot from the last captureUiTree(); keys are the serialized node ids.
    private val nodeMap = LinkedHashMap<String, AccessibilityNodeInfo>()

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        recycleSnapshot()
        return super.onUnbind(intent)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    fun currentPackage(): String? = rootInActiveWindow?.packageName?.toString()

    /** Serializes the active window in training format; refreshes [nodeMap]. */
    fun captureUiTree(): String {
        recycleSnapshot()
        val root = rootInActiveWindow ?: return ""
        val builder = StringBuilder()
        traverse(root, builder)
        return builder.toString().trimEnd()
    }

    /** Returns (success, message). Handles all schema v2 actions. */
    fun executeAction(action: Map<String, Any?>): Pair<Boolean, String> {
        val type = (action["action"] as? String)?.uppercase()
            ?: return false to "missing action"
        return when (type) {
            "CLICK" -> {
                val id = action["target_node_id"]?.toString()
                    ?: return false to "missing target_node_id"
                val forceGesture = action["force_gesture"] as? Boolean ?: false
                clickNode(id, forceGesture)
            }
            "LONG_PRESS" -> {
                val id = action["target_node_id"]?.toString()
                    ?: return false to "missing target_node_id"
                val forceGesture = action["force_gesture"] as? Boolean ?: false
                longPressNode(id, forceGesture)
            }
            "TYPE" -> typeAction(action)
            "SCROLL" -> {
                val direction = action["direction"]?.toString()
                    ?: return false to "missing direction"
                scrollScreen(direction)
            }
            "BACK" -> {
                performGlobalAction(GLOBAL_ACTION_BACK)
                true to "GLOBAL_ACTION_BACK"
            }
            "HOME" -> {
                performGlobalAction(GLOBAL_ACTION_HOME)
                true to "GLOBAL_ACTION_HOME"
            }
            else -> false to "unsupported action '$type' (backend schema v2)"
        }
    }

    /**
     * Types [text] into the focused input (or first visible editable node).
     * With [submit], also fires IME_ENTER (API 30+) so search bars submit.
     */
    fun typeIntoFocusedInput(text: String, submit: Boolean = true): Boolean {
        val root = rootInActiveWindow ?: return false
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        val target = focused?.takeIf { it.isEditable } ?: findFirstEditable(root)
        focused?.let { if (it !== target) it.recycle() }
        if (target == null) return false

        val set = setText(target, text)
        if (set && submit) imeEnter(target)
        target.recycle()
        return set
    }

    private fun typeAction(action: Map<String, Any?>): Pair<Boolean, String> {
        val text = action["text"]?.toString()
            ?: return false to "missing text"
        val submit = action["submit"] as? Boolean ?: true
        val id = action["target_node_id"]?.toString()

        if (id == null) {
            return if (typeIntoFocusedInput(text, submit)) {
                true to "typed into focused input"
            } else {
                false to "TYPE failed: no focused/editable input found"
            }
        }

        val node = nodeMap[id]
            ?: return false to "target_node_id '$id' not in last capture; recapture required"
        if (!node.isEditable) return false to "node '$id' is not editable"

        node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        if (!setText(node, text)) return false to "ACTION_SET_TEXT failed for id '$id'"
        val entered = submit && imeEnter(node)
        return true to "typed into id '$id'" + if (entered) " + IME_ENTER" else ""
    }

    private fun setText(node: AccessibilityNodeInfo, text: String): Boolean {
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    private fun imeEnter(node: AccessibilityNodeInfo): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)

    /** DFS for the first visible editable node; returned ref is owned by caller. */
    private fun findFirstEditable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isVisibleToUser && node.isEditable) return node
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findFirstEditable(child)
            if (found === child) return found
            child.recycle()
            if (found != null) return found
        }
        return null
    }

    private fun clickNode(id: String, forceGesture: Boolean = false): Pair<Boolean, String> {
        val node = nodeMap[id]
            ?: return false to "target_node_id '$id' not in last capture; recapture required"

        // Escalation path: skip ACTION_CLICK entirely and tap the node's center.
        if (forceGesture) {
            return if (dispatchTap(node)) {
                true to "GESTURE_TAP on id '$id' (forced coordinate tap)"
            } else {
                false to "forced gesture tap failed for id '$id'"
            }
        }

        // Walk up to the nearest clickable ancestor (text labels usually aren't clickable).
        var target: AccessibilityNodeInfo? = node
        var hops = 0
        while (target != null && !target.isClickable && hops < 20) {
            target = target.parent
            hops++
        }
        if (target == null) {
            // Compose/custom views often handle touches with no clickable node in the chain.
            return if (dispatchTap(node)) {
                true to "gesture tap on id '$id' (no clickable ancestor)"
            } else {
                false to "no clickable ancestor and gesture tap failed for id '$id'"
            }
        }

        if (target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
            return true to "ACTION_CLICK on id '$id'"
        }
        if (dispatchTap(target)) {
            return true to "gesture tap on id '$id' (ACTION_CLICK rejected)"
        }
        return false to "click failed for id '$id'"
    }

    private fun longPressNode(id: String, forceGesture: Boolean = false): Pair<Boolean, String> {
        val node = nodeMap[id]
            ?: return false to "target_node_id '$id' not in last capture; recapture required"

        if (!forceGesture) {
            var target: AccessibilityNodeInfo? = node
            var hops = 0
            while (target != null && !target.isClickable && hops < 20) {
                target = target.parent
                hops++
            }
            val clickable = target ?: node
            if (clickable.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK)) {
                return true to "ACTION_LONG_CLICK on id '$id'"
            }
        }
        // Fallback: press-and-hold ~600ms at the node's center bounds.
        val rect = Rect()
        node.getBoundsInScreen(rect)
        if (rect.isEmpty) return false to "long press failed for id '$id' (empty bounds)"
        val x = rect.centerX().toFloat()
        val y = rect.centerY().toFloat()
        if (x <= 0f || y <= 0f) return false to "long press failed for id '$id' (bad bounds)"

        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 600L)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return if (dispatchGesture(gesture, null, null)) {
            true to "GESTURE_LONG_PRESS on id '$id' (forced)"
        } else {
            false to "long press gesture failed for id '$id'"
        }
    }

    /**
     * Scrolls content via swipe gestures.
     * "down" = scroll content down (swipe finger up bottom->top)
     * "up" = scroll content up (swipe finger down top->bottom)
     * "right" = scroll content right (swipe finger left right->left)
     * "left" = scroll content left (swipe finger right left->right)
     */
    private fun scrollScreen(direction: String): Pair<Boolean, String> {
        val dm = resources.displayMetrics
        val width = dm.widthPixels.toFloat()
        val height = dm.heightPixels.toFloat()
        val (x0, y0, x1, y1) = when (direction.lowercase()) {
            "down" -> arrayOf(width / 2, height * 0.75f, width / 2, height * 0.25f)
            "up" -> arrayOf(width / 2, height * 0.25f, width / 2, height * 0.75f)
            "right" -> arrayOf(width * 0.75f, height / 2, width * 0.25f, height / 2)
            "left" -> arrayOf(width * 0.25f, height / 2, width * 0.75f, height / 2)
            else -> return false to "unsupported direction '$direction'"
        }
        val path = Path().apply {
            moveTo(x0, y0)
            lineTo(x1, y1)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 400L)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return if (dispatchGesture(gesture, null, null)) {
            true to "SCROLL $direction via gesture"
        } else {
            false to "scroll $direction failed"
        }
    }

    private fun dispatchTap(node: AccessibilityNodeInfo): Boolean {
        val rect = Rect()
        node.getBoundsInScreen(rect)
        if (rect.isEmpty) return false
        val x = rect.centerX().toFloat()
        val y = rect.centerY().toFloat()
        if (x <= 0f || y <= 0f) return false

        val path = Path().apply { moveTo(x, y) }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 10L, 50L))
            .build()
        return dispatchGesture(gesture, null, null)
    }

    private fun traverse(node: AccessibilityNodeInfo, builder: StringBuilder) {
        if (nodeMap.size >= MAX_NODES) return

        val included = isIncluded(node)
        if (included) {
            val id = nodeMap.size.toString()
            nodeMap[id] = node // ownership moves to the snapshot; recycled on next capture
            builder.append(renderLine(node, id)).append('\n')
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            traverse(child, builder)
        }
        if (!included) node.recycle()
    }

    private fun isIncluded(node: AccessibilityNodeInfo): Boolean {
        if (!node.isVisibleToUser) return false
        val className = node.className?.toString().orEmpty()
        return !textOf(node).isBlank() ||
            node.isClickable ||
            node.isEditable ||
            node.isFocused ||
            node.isCheckable ||
            node.viewIdResourceName != null ||
            className.endsWith("Button") ||
            className.contains("EditText") ||
            className.contains("Switch") ||
            className.contains("CheckBox") ||
            className.contains("ToggleButton")
    }

    private fun renderLine(node: AccessibilityNodeInfo, id: String): String {
        val className = node.className?.toString().orEmpty()
        val tag = when {
            className.endsWith("Button") -> "button"
            className.contains("EditText") -> "input"
            else -> "node"
        }
        val sb = StringBuilder()
        sb.append('<').append(tag).append(" id=\"").append(id).append('"')
        shortResId(node.viewIdResourceName)?.let { sb.append(" res=\"").append(escape(it)).append('"') }
        if (node.isClickable) sb.append(" clickable=\"true\"")
        if (node.isEditable) sb.append(" editable=\"true\"")
        if (node.isFocused) sb.append(" focused=\"true\"")
        // Switch/toggle state so the client can tell e.g. Mobile data On vs Off.
        // Rows often aren't checkable themselves — probe descendants (depth <= 3).
        checkableState(node, 3)?.let { (checked, state) ->
            sb.append(" checked=\"").append(checked).append('"')
            if (state.isNotBlank()) sb.append(" state=\"").append(escape(state)).append('"')
        }
        val text = escape(textOf(node))
        sb.append('>').append(text).append("</").append(tag).append('>')
        return sb.toString()
    }

    /** (isChecked, stateDescription) for this node or nearest checkable descendant. */
    private fun checkableState(node: AccessibilityNodeInfo, depth: Int): Pair<Boolean, String>? {
        if (node.isCheckable) return node.isChecked to stateDescriptionOf(node)
        if (depth <= 0) return null
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = checkableState(child, depth - 1)
            child.recycle()
            if (found != null) return found
        }
        return null
    }

    private fun stateDescriptionOf(node: AccessibilityNodeInfo): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            node.stateDescription?.toString().orEmpty()
        } else {
            ""
        }

    private fun textOf(node: AccessibilityNodeInfo): String =
        node.text?.toString()?.takeIf { it.isNotBlank() }
            ?: node.contentDescription?.toString().orEmpty()

    private fun shortResId(viewIdResourceName: String?): String? {
        if (viewIdResourceName.isNullOrBlank()) return null
        // "com.example:id/view_cards" -> "view_cards"; fallback: after last '/'.
        return viewIdResourceName.substringAfter(":id/")
            .substringAfterLast('/')
            .takeIf { it.isNotBlank() }
    }

    private fun escape(value: String): String = value
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")

    private fun recycleSnapshot() {
        nodeMap.values.forEach { it.recycle() }
        nodeMap.clear()
    }
}
