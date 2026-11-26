import XCTest
@testable import CopisteriaNative

final class NativeMusicTests: XCTestCase {
    func testNativeWriterEmitsReadPitchAndSourceMeter() throws {
        let bar=ScoreSymbol(i:0,cls:"measure",post:[:],p:1,n:0,box:[0,0,100,100])
        let note=ScoreSymbol(i:1,cls:"note_quarter",post:[:],p:1,n:0,box:[20,40,30,50]);note.staff=0;note.bar=0
        let staff=ScoreStaff(bars:[0],sp:5,y0:40,y1:60,x0:0,x1:100);staff.system=0;staff.pos=0
        let system=ScoreSystem(staves:[0]);system.columns=[[0]]
        let layout=ScoreLayout(syms:[bar,note],staves:[staff],systems:[system],sp:5,width:100,height:100,ink:false)
        var heads=[String:ReadingHead]();heads["pos"]=ReadingHead(value:"0",probability:1);heads["dots"]=ReadingHead(value:"0",probability:1);heads["voice"]=ReadingHead(value:"1",probability:1);heads["alter"]=ReadingHead(value:"key",probability:1)
        let reading=ScoreReading(layout:layout,tok:[1:SymbolReading(real:1,heads:heads),0:SymbolReading(real:1,heads:["key":ReadingHead(value:"0",probability:1),"time":ReadingHead(value:"3/4",probability:1),"clef":ReadingHead(value:"G2",probability:1)])])
        let xml=try NativeScoreWriter.write(reading)
        XCTAssertTrue(xml.contains("<beats>3</beats>"));XCTAssertTrue(xml.contains("<beat-type>4</beat-type>"));XCTAssertTrue(xml.contains("<step>B</step><octave>4</octave>"));XCTAssertTrue(xml.contains("<divisions>1</divisions>"));XCTAssertTrue(xml.contains("<duration>1</duration>"))
    }

    func testNativeSingingArrangementCreatesFourNamedParts() throws {
        let xml="""
        <?xml version="1.0"?><score-partwise version="4.0"><part-list><score-part id="P1"><part-name>Source</part-name></score-part></part-list><part id="P1"><measure number="1"><attributes><divisions>1</divisions><key><fifths>0</fifths></key><time><beats>4</beats><beat-type>4</beat-type></time><staves>2</staves></attributes><note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><voice>1</voice><staff>1</staff></note><backup><duration>1</duration></backup><note><pitch><step>C</step><octave>3</octave></pitch><duration>1</duration><voice>1</voice><staff>2</staff></note></measure></part></score-partwise>
        """
        let arranged=try NativeSingingArrangement.arrange(xml)
        XCTAssertTrue(arranged.musicXML.contains("<part-name>Treble</part-name>"));XCTAssertTrue(arranged.musicXML.contains("<part-name>Alto</part-name>"));XCTAssertTrue(arranged.musicXML.contains("<part-name>Tenor</part-name>"));XCTAssertTrue(arranged.musicXML.contains("<part-name>Bass</part-name>"));XCTAssertTrue(arranged.report.contains("fallback_notes"));XCTAssertTrue(arranged.musicXML.contains("<notehead>"));XCTAssertTrue(arranged.report.contains("target_key"))
    }
}
