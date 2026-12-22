import Foundation

/// Every tool, in the order the home screen shows them. Add new tools here.
enum Toolbox {
    static let all: [PDFTool] = [
        mergeAnything, mergePDF, splitPDF, organizePDF,
        compressPDF, repairPDF, ocrPDF, archivePDF,
        wordToPDF, powerPointToPDF, excelToPDF, imagesToPDF, ebookToPDF, webToPDF,
        pdfToWord, pdfToPowerPoint, pdfToExcel, pdfToImages, pdfToText, pdfToMarkdown,
        rotatePDF, pageNumbers, watermark, cropPDF, signPDF,
        protectPDF, unlockPDF, redactPDF,
    ]

    static func tool(_ id: String) -> PDFTool? { all.first { $0.id == id } }

    static let pdf: Set<String> = ["pdf"]
    static let word: Set<String> = ["doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "md", "pages"]
    static let slides: Set<String> = ["ppt", "pptx", "pps", "ppsx", "pot", "potx", "odp", "key"]
    static let sheets: Set<String> = ["xls", "xlsx", "ods", "csv", "tsv"]

    static let paperChoices: [ToolOption.Choice] = [.init(id: "a4", title: "A4"), .init(id: "letter", title: "US Letter")]
    static let pagesOption = ToolOption(key: "pages", label: "Pages", kind: .text(prompt: "All pages"),
                                        help: "For example 1-3, 5, 8-")
}
