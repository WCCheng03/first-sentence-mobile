/// Maximum accepted source-file size: 25 MiB.
const int maxLearningMaterialBytes = 25 * 1024 * 1024;

/// Maximum number of characters accepted after text extraction.
const int maxLearningMaterialCharacters = 1000000;

/// Maximum number of pages accepted from a PDF.
const int maxLearningMaterialPdfPages = 500;

/// A PDF page counts as text-bearing at or above this many non-whitespace chars.
const int minPdfTextBearingCharactersPerPage = 40;

/// A PDF must contain at least this many non-whitespace characters overall.
const int minPdfExtractedNonWhitespaceCharacters = 200;

/// Minimum share of PDF pages that must be text-bearing.
const double minPdfTextBearingPageRatio = 0.3;
