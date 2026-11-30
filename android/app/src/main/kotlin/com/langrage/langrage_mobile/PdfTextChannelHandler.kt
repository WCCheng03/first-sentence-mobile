package com.langrage.langrage_mobile

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.Writer
import kotlin.concurrent.thread

internal object PdfTextChannelHandler {
    private const val CHANNEL = "pdf_text"

    fun attach(engine: FlutterEngine, context: Context) {
        PDFBoxResourceLoader.init(context.applicationContext)
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                thread(start = true) {
                    try {
                        val arguments = call.arguments as? Map<*, *>
                            ?: throw IllegalArgumentException("Missing arguments")
                        val path = arguments["path"] as? String
                            ?: throw IllegalArgumentException("Missing path")
                        val password = arguments["password"] as? String ?: ""
                        when (call.method) {
                            "initDoc" -> {
                                val pageCount = PdfTextFileReader.pageCount(
                                    File(path),
                                    password,
                                )
                                postSuccess(
                                    result,
                                    mapOf(
                                        "length" to pageCount,
                                        "info" to emptyMap<String, Any?>(),
                                    ),
                                )
                            }

                            "getDocPageText" -> {
                                val pageNumber = arguments["number"] as? Int
                                    ?: throw IllegalArgumentException("Missing page number")
                                postSuccess(
                                    result,
                                    PdfTextFileReader.pageText(
                                        File(path),
                                        pageNumber,
                                        password,
                                    ),
                                )
                            }

                            else -> post { result.notImplemented() }
                        }
                    } catch (_: PdfTextLimitException) {
                        post {
                            result.error(
                                "TEXT_TOO_LONG",
                                "PDF page text exceeds the import limit",
                                null,
                            )
                        }
                    } catch (_: Exception) {
                        post {
                            result.error(
                                "INVALID_PATH",
                                "PDF file could not be read",
                                null,
                            )
                        }
                    }
                }
            }
    }

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        post { result.success(value) }
    }

    private fun post(action: () -> Unit) {
        Handler(Looper.getMainLooper()).post(action)
    }
}

internal object PdfTextFileReader {
    private const val MAX_PAGE_TEXT_CHARACTERS = 1_000_000

    fun pageCount(file: File, password: String): Int {
        require(file.isFile) { "PDF file is missing" }
        return PDDocument.load(file, password).use { document ->
            document.numberOfPages
        }
    }

    fun pageText(file: File, pageNumber: Int, password: String): String {
        require(file.isFile) { "PDF file is missing" }
        require(pageNumber > 0) { "Page number must be positive" }
        return PDDocument.load(file, password).use { document ->
            require(pageNumber <= document.numberOfPages) {
                "Page number is out of range"
            }
            val writer = BoundedTextWriter(MAX_PAGE_TEXT_CHARACTERS)
            PDFTextStripper().apply {
                startPage = pageNumber
                endPage = pageNumber
            }.writeText(document, writer)
            writer.toString()
        }
    }
}

private class PdfTextLimitException : Exception()

private class BoundedTextWriter(
    private val maxCharacters: Int,
) : Writer() {
    private val content = StringBuilder()

    override fun write(buffer: CharArray, offset: Int, length: Int) {
        require(offset >= 0 && length >= 0 && offset + length <= buffer.size)
        if (length > maxCharacters - content.length) {
            throw PdfTextLimitException()
        }
        content.append(buffer, offset, length)
    }

    override fun flush() = Unit

    override fun close() = Unit

    override fun toString(): String = content.toString()
}
