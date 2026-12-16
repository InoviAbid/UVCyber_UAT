@IsTest
private class XlsxValidationsTest {
    private static final String MAIN = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"';
    private static final String R = 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"';

    /**
     * A hand-built workbook in the shape Excel itself writes (shared strings, relative rel targets,
     * a defined name, Excel 2010 x14 rules), which openpyxl does not produce.
     */
    private static Blob excelStyleWorkbook() {
        Compression.ZipWriter w = new Compression.ZipWriter();
        w.addEntry('xl/workbook.xml', Blob.valueOf(
            '<workbook ' + MAIN + ' ' + R + '><sheets>'
            + '<sheet name="Questionnaire" sheetId="1" r:id="rId1"/>'
            + '<sheet name="Lists" sheetId="2" state="hidden" r:id="rId2"/>'
            + '</sheets><definedNames><definedName name="YesNo">Lists!$A$1:$A$2</definedName></definedNames></workbook>'));
        w.addEntry('xl/_rels/workbook.xml.rels', Blob.valueOf(
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            + '<Relationship Id="rId1" Type="worksheet" Target="worksheets/sheet1.xml"/>'
            + '<Relationship Id="rId2" Type="worksheet" Target="worksheets/sheet2.xml"/>'
            + '<Relationship Id="rId3" Type="sharedStrings" Target="sharedStrings.xml"/>'
            + '</Relationships>'));
        w.addEntry('xl/sharedStrings.xml', Blob.valueOf(
            '<sst ' + MAIN + '><si><t>Yes</t></si><si><r><t>Partial</t></r><r><t>ly</t></r></si></sst>'));
        w.addEntry('xl/worksheets/sheet1.xml', Blob.valueOf(
            '<worksheet ' + MAIN + ' ' + R + ' xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">'
            + '<sheetData><row r="1"><c r="G1" t="s"><v>1</v></c></row><row r="2"><c r="G2"><v>3</v></c></row></sheetData>'
            + '<dataValidations count="3">'
            + '<dataValidation type="list" allowBlank="1" sqref="D5:D9 D12"><formula1>YesNo</formula1></dataValidation>'
            + '<dataValidation type="list" sqref="$E$5"><formula1>$G$1:$G$2</formula1></dataValidation>'
            + '<dataValidation type="whole" sqref="H5"><formula1>0</formula1></dataValidation>'
            + '</dataValidations>'
            + '<extLst><ext uri="{CCE6A557-97BC-4b89-ADB6-D9C93CAAB3DF}" xmlns:x14="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main">'
            + '<x14:dataValidations count="2" xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main">'
            + '<x14:dataValidation type="list" allowBlank="1"><x14:formula1><xm:f>\'Lists\'!$A$1:$A$2</xm:f></x14:formula1><xm:sqref>F5:F20</xm:sqref></x14:dataValidation>'
            + '<x14:dataValidation type="decimal"><x14:formula1><xm:f>1</xm:f></x14:formula1><xm:sqref>J5</xm:sqref></x14:dataValidation>'
            + '</x14:dataValidations></ext></extLst></worksheet>'));
        w.addEntry('xl/worksheets/sheet2.xml', Blob.valueOf(
            '<worksheet ' + MAIN + '><sheetData>'
            + '<row r="1"><c r="A1" t="s"><v>0</v></c></row>'
            + '<row r="2"><c r="A2" t="inlineStr"><is><r><t>N</t></r><r><t>o</t></r></is></c></row>'
            + '</sheetData></worksheet>'));
        return w.getArchive();
    }

    @IsTest
    static void readsExcelStyleRules() {
        XlsxValidations.Result v = XlsxValidations.read(excelStyleWorkbook());
        List<String> yesNo = new List<String>{ 'Yes', 'No' };

        Assert.areEqual(yesNo, v.allowedValues('Questionnaire', 'D5'), 'defined name');
        Assert.areEqual(yesNo, v.allowedValues('Questionnaire', 'D9'), 'end of range');
        Assert.areEqual(yesNo, v.allowedValues('Questionnaire', 'D12'), 'second sqref part');
        Assert.isNull(v.allowedValues('Questionnaire', 'D10'), 'gap between sqref parts');
        Assert.areEqual(new List<String>{ 'Partially', '3' }, v.allowedValues('Questionnaire', 'E5'), 'same-sheet range, rich shared string and number');
        Assert.areEqual(yesNo, v.allowedValues('Questionnaire', 'F17'), 'x14 rule pointing at another sheet');
        Assert.isNull(v.allowedValues('Questionnaire', 'H5'), 'non-list rule ignored');
        Assert.isNull(v.allowedValues('Questionnaire', 'J5'), 'non-list x14 rule ignored');
        Assert.isNull(v.allowedValues('Lists', 'A1'));
        Assert.areEqual(3, v.rules.size());
    }

    @IsTest
    static void readsMockWorkbook() {
        Blob file = [SELECT Body FROM StaticResource WHERE Name = 'RFx_Mock_Workbook' LIMIT 1].Body;
        XlsxValidations.Result v = XlsxValidations.read(file);
        Assert.areEqual(new List<String>{ 'C', 'PC', 'NC' }, v.allowedValues('Vendor Response', 'C14'));
        Assert.areEqual('Lists!$A$1:$A$3', v.rules[1].source);
    }

    @IsTest
    static void workbookWithoutRulesHasNone() {
        Compression.ZipWriter w = new Compression.ZipWriter();
        w.addEntry('xl/workbook.xml', Blob.valueOf('<workbook ' + MAIN + ' ' + R + '><sheets><sheet name="S" sheetId="1" r:id="rId1"/><sheet name="Missing" sheetId="2" r:id="rId9"/></sheets></workbook>'));
        w.addEntry('xl/_rels/workbook.xml.rels', Blob.valueOf('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Target="/xl/worksheets/s.xml"/></Relationships>'));
        w.addEntry('xl/worksheets/s.xml', Blob.valueOf('<worksheet ' + MAIN + '><sheetData/>'
            + '<dataValidations count="2"><dataValidation type="list" sqref="A1"><formula1>Nowhere!$A$1</formula1></dataValidation>'
            + '<dataValidation type="list" sqref="A2"></dataValidation></dataValidations></worksheet>'));
        XlsxValidations.Result v = XlsxValidations.read(w.getArchive());
        Assert.areEqual(0, v.allowedValues('S', 'A1').size(), 'list on a sheet that does not exist');
        Assert.areEqual(0, v.allowedValues('S', 'A2').size(), 'list with no formula');
    }

    @IsTest
    static void rejectsFilesThatAreNotWorkbooks() {
        try {
            XlsxValidations.read(Blob.valueOf('not a zip'));
            Assert.fail('Expected XlsxException');
        } catch (XlsxValidations.XlsxException e) {
            Assert.isTrue(e.getMessage().contains('not a valid .xlsx'));
        }
        Compression.ZipWriter w = new Compression.ZipWriter();
        w.addEntry('word/document.xml', Blob.valueOf('<doc/>'));
        try {
            XlsxValidations.read(w.getArchive());
            Assert.fail('Expected XlsxException');
        } catch (XlsxValidations.XlsxException e) {
            Assert.isTrue(e.getMessage().contains('xl/workbook.xml'));
        }
    }

    @IsTest
    static void convertsCellAddresses() {
        Assert.areEqual(new Integer[]{ 14, 3 }, XlsxValidations.cellToRowCol('C14'));
        Assert.areEqual(new Integer[]{ 7, 28 }, XlsxValidations.cellToRowCol('$AB$7'));
        Assert.areEqual('C', XlsxValidations.colLetters(3));
        Assert.areEqual('Z', XlsxValidations.colLetters(26));
        Assert.areEqual('AB', XlsxValidations.colLetters(28));
    }
}