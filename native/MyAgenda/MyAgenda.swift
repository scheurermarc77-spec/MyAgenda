import SwiftUI
import EventKit
import EventKitUI
import UserNotifications

@main struct MyAgendaApp: App {
 @StateObject private var model = AgendaModel()
 var body: some Scene { WindowGroup { AgendaView().environmentObject(model) } }
}
@MainActor final class AgendaModel: ObservableObject {
 let store = EKEventStore()
 @Published var calendars: [EKCalendar] = []
 @Published var events: [EKEvent] = []
 @Published var error = ""
 @Published var anchor = Calendar.current.startOfDay(for: Date())
 @Published var placements: [String:String] = UserDefaults.standard.dictionary(forKey:"placements") as? [String:String] ?? [:]
 let cal = Calendar.current
 func start() async {
  do {
   guard try await store.requestFullAccessToEvents() else { error = "Bitte Kalenderzugriff in den Einstellungen erlauben."; return }
   reload()
  } catch { self.error = error.localizedDescription }
 }
 func reload() {
  guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
  calendars = store.calendars(for: .event).sorted { $0.title < $1.title }
  let month = cal.dateInterval(of: .month, for: anchor)!.start
  let start = weekStart(month)
  let end = cal.date(byAdding: .day, value: 70, to: start)!
  events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars)).sorted { $0.startDate < $1.startDate }
 }
 func place(_ c: EKCalendar) -> String { placements[c.calendarIdentifier] ?? (["kalender","1:1 mit remo","sj_26_27_sl"].contains(c.title.lowercased()) ? "R" : "L") }
 func set(_ c: EKCalendar,_ p: String) { placements[c.calendarIdentifier] = p; UserDefaults.standard.set(placements, forKey:"placements") }
 func items(_ date: Date,_ side: String,_ query: String) -> [EKEvent] {
  let start = cal.startOfDay(for: date), end = cal.date(byAdding:.day,value:1,to:start)!
  return events.filter { $0.startDate < end && $0.endDate > start && place($0.calendar) == side && (query.isEmpty || ($0.title ?? "").localizedCaseInsensitiveContains(query) || ($0.location ?? "").localizedCaseInsensitiveContains(query)) }.sorted { a,b in a.isAllDay != b.isAllDay ? a.isAllDay : a.startDate < b.startDate }
 }
 func weekStart(_ date: Date) -> Date { let d = cal.startOfDay(for:date); return cal.date(byAdding:.day,value:-((cal.component(.weekday,from:d)+5)%7),to:d)! }
 func move(_ days: Int) { anchor = cal.date(byAdding:.day,value:days,to:anchor)!; reload() }
}
struct AgendaView: View {
 @EnvironmentObject var model: AgendaModel
 @Environment(\.scenePhase) var phase
 @State private var viewMode = 0
 private var weekly: Bool { viewMode == 1 }
 @State private var calendarName = ""
 @State private var newCalendar = false
 @State private var settings = false
 @State private var query = ""
 @State private var edit: EditItem?
 @State private var selectedDate = Date()
 @State private var datePicker = false
 var body: some View {
  NavigationStack {
   VStack(spacing:6) {
    HStack { Button { navigate(-1) } label: { Image(systemName:"chevron.left") }; Spacer(); Button { selectedDate = model.anchor; datePicker = true } label: { Text(model.anchor.formatted(date:.abbreviated,time:.omitted)) }; Spacer(); Button("Heute") { model.anchor = model.cal.startOfDay(for:Date()); model.reload() }; Spacer(); Button { navigate(1) } label: { Image(systemName:"chevron.right") } }.padding(.horizontal)
    if !model.error.isEmpty { Text(model.error).foregroundStyle(.red).font(.footnote) }
    Picker("Ansicht",selection:$viewMode) { Text("Agenda").tag(0); Text("Woche").tag(1); Text("Monat").tag(2) }.pickerStyle(.segmented).padding(.horizontal)
    ScrollView { LazyVStack(spacing:8) {
     if viewMode == 2 { monthGrid() }
     ForEach(0..<(viewMode == 2 ? 1 : weekly ? 7 : 30),id:\.self) { offset in
      let base = weekly ? model.weekStart(model.anchor) : model.anchor
      let date = model.cal.date(byAdding:.day,value:offset,to:base)!
      VStack(alignment:.leading,spacing:4) {
       HStack { Text(date.formatted(.dateTime.weekday(.wide).day().month().year())).font(.headline); Spacer(); Button { createEvent(date) } label: { Image(systemName:"plus.circle") }.accessibilityLabel("Termin an diesem Tag erstellen") }.padding(8).foregroundStyle(.white).background(model.cal.isDateInToday(date) ? Color.teal : Color.blue,in:RoundedRectangle(cornerRadius:9))
       HStack(alignment:.top,spacing:6) { column(date,"L"); column(date,"R") }
      }
     }
    }.padding(.horizontal,10) }
   }
   .navigationTitle("MyAgenda").navigationBarTitleDisplayMode(.inline)
   .toolbar { ToolbarItemGroup(placement:.topBarTrailing) {
    Button { createEvent(model.anchor) } label: { Image(systemName:"plus") }
    Button { settings = true } label: { Image(systemName:"gearshape") }
   }}
   .searchable(text:$query,prompt:"Termine suchen")
   .sheet(isPresented:$settings) { NavigationStack { List(model.calendars,id:\.calendarIdentifier) { c in VStack(alignment:.leading) { Text(c.title); Picker("Spalte",selection:Binding(get:{model.place(c)},set:{model.set(c,$0)})) { Text("Links").tag("L"); Text("Rechts").tag("R"); Text("Aus").tag("O") }.pickerStyle(.segmented) } }.navigationTitle("Einstellungen").toolbar { ToolbarItem(placement:.topBarLeading) { Button { calendarName = ""; newCalendar = true } label: { Image(systemName:"plus") }.accessibilityLabel("Kalender hinzufügen") }; ToolbarItem(placement:.topBarTrailing) { Button("Fertig") { settings = false } } }.alert("Neuer Kalender",isPresented:$newCalendar) { TextField("Kalendername",text:$calendarName); Button("Abbrechen",role:.cancel) {}; Button("Erstellen") { addCalendar() } } } }
   .sheet(isPresented:$datePicker) { NavigationStack { DatePicker("Datum",selection:$selectedDate,displayedComponents:.date).datePickerStyle(.graphical).padding().navigationTitle("Datum auswählen").toolbar { Button("Fertig") { model.anchor = model.cal.startOfDay(for:selectedDate); model.reload(); datePicker = false } } } }
   .sheet(item:$edit,onDismiss:{model.reload()}) { item in EventEditor(store:model.store,event:item.event) }
   .task { await model.start() }
   .onChange(of:phase) { _,value in if value == .active { model.reload() } }
   .onReceive(NotificationCenter.default.publisher(for:.EKEventStoreChanged)) { _ in model.reload() }
  }
 }
 func navigate(_ direction:Int) {
  if viewMode == 2 { model.anchor = model.cal.date(byAdding:.month,value:direction,to:model.anchor)!; model.reload() }
  else { model.move(direction * 7) }
 }
 func createEvent(_ date:Date) {
  guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { model.error = "Bitte Kalenderzugriff erlauben."; return }
  guard let calendar = model.store.defaultCalendarForNewEvents ?? model.calendars.first(where: { $0.allowsContentModifications }) else { model.error = "Bitte zuerst einen beschreibbaren Kalender einrichten."; return }
  let event = EKEvent(eventStore:model.store)
  event.calendar = calendar
  let now = Date()
  event.startDate = model.cal.isDateInToday(date) ? now : model.cal.date(bySettingHour:9,minute:0,second:0,of:date)!
  event.endDate = event.startDate.addingTimeInterval(3600)
  edit = EditItem(event:event)
 }
 func addCalendar() {
  let name = calendarName.trimmingCharacters(in:.whitespacesAndNewlines)
  guard !name.isEmpty else { return }
  guard let source = model.store.sources.first(where: { $0.sourceType == .local }) ?? model.store.defaultCalendarForNewEvents?.source else { model.error = "Keine geeignete Kalenderquelle verfügbar."; return }
  let calendar = EKCalendar(for:.event,eventStore:model.store)
  calendar.title = name
  calendar.source = source
  do { try model.store.saveCalendar(calendar,commit:true); model.reload() } catch { model.error = error.localizedDescription }
 }
 func monthGrid() -> some View {
  let first = model.cal.dateInterval(of:.month,for:model.anchor)!.start
  let base = model.weekStart(first)
  return VStack(spacing:4) {
   Text(first.formatted(.dateTime.month(.wide).year())).font(.headline)
   LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:3),count:7),spacing:4) {
    ForEach(["Mo","Di","Mi","Do","Fr","Sa","So"],id:\.self) { label in Text(label).font(.caption2).foregroundStyle(.secondary) }
    ForEach(0..<42,id:\.self) { offset in
     let date = model.cal.date(byAdding:.day,value:offset,to:base)!
     let items = model.items(date,"L",query) + model.items(date,"R",query)
     let selected = model.cal.isDate(date,inSameDayAs:model.anchor)
     Button { model.anchor = date; model.reload() } label: {
      VStack(spacing:3) {
       Text(String(model.cal.component(.day,from:date))).font(.caption).fontWeight(selected ? .bold : .regular)
       HStack(spacing:2) { ForEach(Array(items.prefix(4).enumerated()),id:\.offset) { _,event in Circle().fill(Color(cgColor:event.calendar.cgColor)).frame(width:4,height:4) } }.frame(height:5)
      }.frame(maxWidth:.infinity,minHeight:35).foregroundStyle(selected ? Color.white : model.cal.isDate(date,equalTo:first,toGranularity:.month) ? Color.primary : Color.secondary)
       .background(selected ? Color.blue : model.cal.isDateInToday(date) ? Color.teal.opacity(0.2) : Color.clear,in:RoundedRectangle(cornerRadius:6))
     }.buttonStyle(.plain).accessibilityLabel(date.formatted(date:.complete,time:.omitted)+", "+String(items.count)+" Termine")
    }
   }
  }.padding(8).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:10))
 }
 func column(_ date:Date,_ side:String) -> some View {
  VStack(spacing:4) { ForEach(Array(model.items(date,side,query).enumerated()),id:\.offset) { _,event in EventCard(event:event,compact:weekly,onEdit:{edit = EditItem(event:event)}) } }.frame(maxWidth:.infinity,alignment:.topLeading)
 }
}
struct EventCard: View {
 let event: EKEvent
 let compact: Bool
 let onEdit: () -> Void
 @State private var expanded = false
 var body: some View {
  TimelineView(.periodic(from:.now,by:30)) { context in
   let past = event.endDate <= context.date
   let live = !event.isAllDay && event.startDate <= context.date && !past
   VStack(alignment:.leading,spacing:2) {
    if !event.isAllDay { Text(compact ? event.startDate.formatted(date:.omitted,time:.shortened) : event.startDate.formatted(date:.omitted,time:.shortened)+" – "+event.endDate.formatted(date:.omitted,time:.shortened)).font(.caption2) }
    if event.isAllDay && (!compact || expanded) { Text("Ganztägig").font(.caption2) }
    Text(event.title ?? "Ohne Titel").font(compact ? .caption : .subheadline).fontWeight(.medium)
    if (!compact || expanded),let location = event.location,!location.isEmpty { Label(location,systemImage:"mappin").font(.caption2) }
    if compact && expanded && !event.isAllDay { Text(event.endDate.formatted(date:.omitted,time:.shortened)).font(.caption2) }
    if live && !compact { Text("Läuft jetzt").font(.caption2).foregroundStyle(.orange) }
    if (!compact || expanded) && event.calendar.allowsContentModifications { Button(action:onEdit) { Image(systemName:"pencil").font(.caption2) }.frame(maxWidth:.infinity,alignment:.trailing) }
   }.padding(6).frame(maxWidth:.infinity,alignment:.leading)
    .foregroundStyle(past ? Color.secondary : Color.primary)
    .background(live ? Color.orange.opacity(0.15) : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:7))
    .overlay(alignment:.leading) { RoundedRectangle(cornerRadius:2).fill(past ? Color.gray.opacity(0.4) : Color(cgColor:event.calendar.cgColor)).frame(width:3) }
    .contentShape(Rectangle()).onTapGesture { if compact { expanded.toggle() } }
  }
 }
}
struct EditItem: Identifiable { let id = UUID(); let event:EKEvent }
struct EventEditor: UIViewControllerRepresentable {
 let store: EKEventStore
 let event: EKEvent
 @Environment(\.dismiss) var dismiss
 func makeUIViewController(context:Context) -> EKEventEditViewController { let vc = EKEventEditViewController(); vc.eventStore = store; vc.event = event; vc.editViewDelegate = context.coordinator; return vc }
 func updateUIViewController(_ vc:EKEventEditViewController,context:Context) {}
 func makeCoordinator() -> Coordinator { Coordinator(self) }
 class Coordinator:NSObject,EKEventEditViewDelegate { let parent:EventEditor; init(_ parent:EventEditor){self.parent=parent}; func eventEditViewController(_ controller:EKEventEditViewController,didCompleteWith action:EKEventEditViewAction){parent.dismiss()} }
}
