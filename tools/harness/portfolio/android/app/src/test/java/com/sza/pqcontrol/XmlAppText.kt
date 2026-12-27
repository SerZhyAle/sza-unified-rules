package com.sza.pqcontrol

import com.sza.pqcontrol.domain.text.AppText
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element

/** JVM-test [AppText] that reads the real resource XML; the default is the English set. */
class XmlAppText(resourceDir: String = "values") : AppText {
    private val namesById: Map<Int, String> =
        R.string::class.java.fields.associate { it.getInt(null) to it.name }

    private val values: Map<String, String> = run {
        val nodes = DocumentBuilderFactory.newInstance()
            .newDocumentBuilder()
            .parse(File("src/main/res/$resourceDir/strings.xml"))
            .getElementsByTagName("string")
        (0 until nodes.length).map { nodes.item(it) as Element }.associate {
            it.getAttribute("name") to it.textContent.replace("\\\"", "\"").replace("\\'", "'")
        }
    }

    override fun get(id: Int, vararg args: Any): String {
        val value = values.getValue(namesById.getValue(id))
        return if (args.isEmpty()) value else String.format(Locale.ROOT, value, *args)
    }
}
