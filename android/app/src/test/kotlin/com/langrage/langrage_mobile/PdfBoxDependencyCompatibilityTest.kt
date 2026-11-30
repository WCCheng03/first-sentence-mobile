package com.langrage.langrage_mobile

import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Test

class PdfBoxDependencyCompatibilityTest {
    @Test
    fun readerReportsTheDocumentPageCount() {
        val file = File.createTempFile("pdfbox-page-count-", ".pdf")
        try {
            PDDocument().use { document ->
                document.addPage(PDPage())
                document.save(file)
            }

            assertEquals(1, PdfTextFileReader.pageCount(file, ""))
        } finally {
            file.delete()
        }
    }

    @Test
    fun encryptedPdfRoundTripsWithTheResolvedBouncyCastleVersion() {
        val file = File.createTempFile("pdfbox-bouncycastle-", ".pdf")
        try {
            PDDocument().use { document ->
                document.addPage(PDPage())
                document.protect(
                    StandardProtectionPolicy(
                        "owner-password",
                        "user-password",
                        AccessPermission(),
                    ),
                )
                document.save(file)
            }

            PDDocument.load(file, "user-password").use { reopened ->
                assertEquals(1, reopened.numberOfPages)
            }
        } finally {
            file.delete()
        }
    }
}
