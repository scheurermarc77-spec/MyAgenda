import SwiftUI
import EventKit
import EventKitUI
import CoreLocation
import MapKit
import UserNotifications

@main struct MyAgendaApp: App {
 @StateObject private var model = AgendaModel()
 var body: some Scene { WindowGroup { AgendaView().environmentObject(model) } }
}
@MainActor final class AgendaModel: ObservableObject {
 let store = EKEventStore()
 @Published var calendars: [EKCalendar] = []
 @Published var events: [EKEvent] = []
 @Published private(set) var upcomingTickerEvents: [EKEvent] = []
 @Published var error = ""
 @Published var remindersEnabled = UserDefaults.standard.object(forKey:"remindersEnabled") as? Bool ?? true
 private var reminderTask: Task<Void,Never>?
 private var cachedStart: Date?
 private var cachedEnd: Date?
 @Published var reminderStatus = ""
 @Published var anchor = Calendar.current.startOfDay(for: Date())
 @Published var placements: [String:String] = UserDefaults.standard.dictionary(forKey:"placements") as? [String:String] ?? [:]
 let cal = Calendar.current
 func start() async {
  do {
   guard try await store.requestFullAccessToEvents() else { error = "Bitte Kalenderzugriff in den Einstellungen erlauben."; return }
   reload(refreshSources:true)
  } catch { self.error = error.localizedDescription }
 }
 func reload(refreshSources: Bool = false, updateReminders: Bool = true) {
  guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
  if refreshSources { store.refreshSourcesIfNecessary() }
  calendars = store.calendars(for: .event).sorted { $0.title < $1.title }
  let month = cal.dateInterval(of: .month, for: anchor)!.start
  let start = cal.date(byAdding:.day,value:-7,to:weekStart(month))!
  let end = cal.date(byAdding: .day, value: 80, to: start)!
  cachedStart = start
  cachedEnd = end
  events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars)).sorted { $0.startDate < $1.startDate }
  if updateReminders { refreshTickerEvents(); scheduleReminders() }
 }
 func refreshTickerEvents() {
  guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { upcomingTickerEvents = []; return }
  let now = Date()
  let end = cal.date(byAdding:.year,value:1,to:now)!
  upcomingTickerEvents = store.events(matching:store.predicateForEvents(withStart:now,end:end,calendars:calendars))
   .filter { !$0.isAllDay && $0.startDate >= now }
   .sorted { $0.startDate < $1.startDate }
 }
 func nextTickerEvent(side:String,now:Date) -> EKEvent? {
  upcomingTickerEvents.first { $0.startDate >= now && $0.calendar != nil && place($0.calendar) == side }
 }
 func ensureCoverage(around date: Date) {
  guard let start = cachedStart, let end = cachedEnd else { reload(updateReminders:false); return }
  let margin: TimeInterval = 7 * 86400
  if date.timeIntervalSince(start) < margin || end.timeIntervalSince(date) < margin {
   reload(updateReminders:false)
  }
 }
 func place(_ c: EKCalendar) -> String { placements[c.calendarIdentifier] ?? (["kalender","1:1 mit remo","sj_26_27_sl"].contains(c.title.lowercased()) ? "R" : "L") }
 func set(_ c: EKCalendar,_ p: String) { placements[c.calendarIdentifier] = p; UserDefaults.standard.set(placements, forKey:"placements"); scheduleReminders() }
 func setReminders(_ enabled: Bool) {
  remindersEnabled = enabled
  UserDefaults.standard.set(enabled,forKey:"remindersEnabled")
  scheduleReminders()
 }
 func scheduleReminders() {
  reminderTask?.cancel()
  reminderTask = Task { await refreshReminders() }
 }
 private func refreshReminders() async {
  let center = UNUserNotificationCenter.current()
  let existing = await center.pendingNotificationRequests()
  guard !Task.isCancelled else { return }
  let own = existing.filter { $0.identifier.hasPrefix("myagenda-") }
  if !remindersEnabled {
   center.removePendingNotificationRequests(withIdentifiers:own.map(\.identifier))
   reminderStatus = "Aus"
   return
  }
  do {
   let permitted = try await center.requestAuthorization(options:[.alert,.sound,.badge])
   guard !Task.isCancelled else { return }
   guard permitted else { reminderStatus = "Mitteilungen nicht erlaubt"; return }
   let now = Date()
   let end = cal.date(byAdding:.year,value:1,to:now)!
   let upcoming = store.events(matching:store.predicateForEvents(withStart:now,end:end,calendars:calendars)).filter { !$0.isAllDay && $0.startDate.timeIntervalSince(now)>1800 && place($0.calendar) != "O" }.sorted { $0.startDate < $1.startDate }
   let capacity = max(0,min(60,60-(existing.count-own.count)))
   var requests = [UNNotificationRequest]()
   var seen = Set<String>()
   for event in upcoming {
    if requests.count >= capacity { break }
    let id = "myagenda-"+event.calendar.calendarIdentifier+"-"+event.calendarItemIdentifier+"-"+String(event.startDate.timeIntervalSince1970)
    guard seen.insert(id).inserted else { continue }
    let content = UNMutableNotificationContent()
    content.title = "MyAgenda · in 30 Minuten"
    content.body = event.startDate.formatted(date:.omitted,time:.shortened)+" · "+(event.title ?? "Termin")
    content.sound = .default
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval:max(1,event.startDate.timeIntervalSinceNow-1800),repeats:false)
    requests.append(UNNotificationRequest(identifier:id,content:content,trigger:trigger))
   }
   guard !Task.isCancelled else { return }
   let ids = Set(requests.map(\.identifier))
   center.removePendingNotificationRequests(withIdentifiers:own.filter { !ids.contains($0.identifier) }.map(\.identifier))
   for request in requests {
    guard !Task.isCancelled else { return }
    try await center.add(request)
   }
   reminderStatus = String(requests.count)+" Erinnerungen geplant"
  } catch { if !Task.isCancelled { reminderStatus = "Erinnerungen nicht verfügbar" } }
 }
 func searchDates(_ query:String) -> [Date] {
  guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { return [] }
  let start = cal.startOfDay(for:Date())
  let end = cal.date(byAdding:.year,value:1,to:start)!
  let matches = store.events(matching:store.predicateForEvents(withStart:start,end:end,calendars:calendars)).filter { matchesQuery($0,query) && place($0.calendar) != "O" }
  var dates = Set<Date>()
  for event in matches {
   var date = max(start,cal.startOfDay(for:event.startDate))
   while date < end && (date < event.endDate || date <= event.startDate) {
    dates.insert(date)
    date = cal.date(byAdding:.day,value:1,to:date)!
   }
  }
  return dates.sorted()
 }
 func matchesQuery(_ event:EKEvent,_ query:String) -> Bool {
  query.isEmpty || (event.title ?? "").localizedCaseInsensitiveContains(query) || (event.location ?? "").localizedCaseInsensitiveContains(query) || event.calendar.title.localizedCaseInsensitiveContains(query)
 }
 func items(_ date: Date,_ side: String,_ query: String) -> [EKEvent] {
  let start = cal.startOfDay(for: date), end = cal.date(byAdding:.day,value:1,to:start)!
  guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { return [] }
  let covered = cachedStart.map { $0 <= start } == true && cachedEnd.map { $0 >= end } == true
  let source = query.isEmpty && covered ? events : store.events(matching:store.predicateForEvents(withStart:start,end:end,calendars:calendars))
  return source.filter { $0.startDate < end && ($0.endDate > start || $0.startDate >= start) && place($0.calendar) == side && matchesQuery($0,query) }.sorted { a,b in a.isAllDay != b.isAllDay ? a.isAllDay : a.startDate < b.startDate }
 }
 func weekStart(_ date: Date) -> Date { let d = cal.startOfDay(for:date); return cal.date(byAdding:.day,value:-((cal.component(.weekday,from:d)+5)%7),to:d)! }
 func move(_ days: Int) { anchor = cal.date(byAdding:.day,value:days,to:anchor)!; reload() }
}
private struct NextEventMarquee: View {
 let text: String
 @Environment(\.accessibilityReduceMotion) private var reduceMotion
 @State private var textWidth: CGFloat = 0
 @State private var started = Date()
 var body: some View {
  HStack(spacing:7) {
   Image(systemName:"clock").font(.caption.weight(.semibold))
   GeometryReader { geometry in
    TimelineView(.animation(paused:reduceMotion)) { context in
     let distance = geometry.size.width + max(textWidth,1) + 24
     let elapsed = max(0,context.date.timeIntervalSince(started))
     let x = geometry.size.width - CGFloat(elapsed * 52).truncatingRemainder(dividingBy:distance)
     Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
      .fixedSize(horizontal:true,vertical:false)
      .background {
       GeometryReader { label in
        Color.clear.onAppear { textWidth = label.size.width }
         .onChange(of:label.size.width) { _,width in textWidth = width }
       }
      }
      .offset(x:reduceMotion ? 0 : x)
      .frame(maxHeight:.infinity,alignment:.leading)
    }
   }.clipped()
  }
  .frame(height:30)
  .padding(.horizontal,10)
  .foregroundStyle(Color.primary)
  .background(Color.blue.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
  .onChange(of:text) { _,_ in started = Date() }
 }
}
private struct HeaderCalendar: View {
 @Environment(\.accessibilityReduceMotion) private var reduceMotion
 @State private var day = 1

 var body: some View {
  VStack(spacing:0) {
   Color(red:0.75,green:0.12,blue:0.19).frame(height:8)
   Text(day.formatted())
    .font(.system(size:13,weight:.bold).monospacedDigit())
    .foregroundStyle(Color(red:0.08,green:0.16,blue:0.32))
    .contentTransition(.numericText(countsDown:false))
    .frame(maxWidth:.infinity,maxHeight:.infinity)
    .background(.white)
  }
  .frame(width:26,height:26)
  .clipShape(RoundedRectangle(cornerRadius:5))
  .overlay(alignment:.top) {
   HStack(spacing:8) {
    ForEach(0..<2) { _ in
     Capsule()
      .fill(Color(white:0.95))
      .frame(width:3,height:7)
      .shadow(color:.black.opacity(0.5),radius:0.5,y:1)
    }
   }
   .offset(y:-2)
  }
  .accessibilityHidden(true)
  .task {
   while !Task.isCancelled {
    do {
     try await Task.sleep(for:.seconds(1))
    } catch {
     return
    }
    withAnimation(reduceMotion ? nil : .easeInOut(duration:0.18)) {
     day = day % 31 + 1
    }
   }
  }
 }
}

struct AgendaView: View {
 @EnvironmentObject var model: AgendaModel
 @Environment(\.scenePhase) var phase
 @State private var viewMode = 0
 @State private var navigationStart = Calendar.current.startOfDay(for:Date())
 @State private var scrollTarget: Date?
 @State private var dailyScrollGeneration = 0
 @State private var restoringToday = false
 @State private var dailyFirst = Calendar.current.date(byAdding:.day,value:-35,to:Calendar.current.startOfDay(for:Date()))!
 @State private var dailyLast = Calendar.current.date(byAdding:.day,value:35,to:Calendar.current.startOfDay(for:Date()))!
 @State private var dailyPosition: Date? = Calendar.current.startOfDay(for:Date())
 private var dailyDates: [Date] {
  let count = model.cal.dateComponents([.day],from:dailyFirst,to:dailyLast).day ?? 0
  return (0...max(0,count)).compactMap { model.cal.date(byAdding:.day,value:$0,to:dailyFirst) }
 }
 private var continuousDayMode: Bool { viewMode == 0 && searchTerm.isEmpty }
 private let navy = Color(red:0.09,green:0.21,blue:0.47)
 private let monthBlue = Color(red:0.22,green:0.49,blue:0.78)
 private let todayGreen = Color(red:0.03,green:0.49,blue:0.40)
 private var currentYear: Int { model.cal.component(.year,from:Date()) }
 private var yearChoices: [Int] { Array((min(currentYear-1,model.cal.component(.year,from:navigationStart)))...(max(currentYear+4,model.cal.component(.year,from:navigationStart)))) }
 private var navigationEnd: Date { model.cal.date(byAdding:.day,value:6,to:navigationStart)! }
 private var weekly: Bool { viewMode == 1 }
 @State private var calendarName = ""
 @State private var newCalendar = false
 @State private var settings = false
 @State private var showTasks = false
 @State private var query = ""
 @AppStorage("nextEventTickerSide") private var tickerSide = "R"
 @AppStorage("quickSearchTerm1") private var quickTerm1 = ""
 @AppStorage("quickSearchTerm2") private var quickTerm2 = ""
 @AppStorage("quickSearchTerm3") private var quickTerm3 = ""
 @AppStorage("quickSearchSymbol1") private var quickSymbol1 = ""
 @AppStorage("quickSearchSymbol2") private var quickSymbol2 = ""
 @AppStorage("quickSearchSymbol3") private var quickSymbol3 = ""
 @State private var activeQuickSearch: Int? = nil
 private var quickTerms: [String] { [quickTerm1,quickTerm2,quickTerm3].map { $0.trimmingCharacters(in:.whitespacesAndNewlines) } }
 private var quickSymbols: [String] { [quickSymbol1,quickSymbol2,quickSymbol3].map { String($0.trimmingCharacters(in:.whitespacesAndNewlines).prefix(1)) } }
 private var activeShortcutTerm: String? {
  if let index = activeQuickSearch, quickTerms.indices.contains(index), !quickTerms[index].isEmpty { return quickTerms[index] }
  return nil
 }
 @State private var pastExpanded = false
 private var searchTerm: String { activeShortcutTerm ?? query.trimmingCharacters(in:.whitespacesAndNewlines) }
 private var visibleDates: [Date] {
  if !searchTerm.isEmpty { return model.searchDates(searchTerm) }
  let base = weekly ? model.weekStart(model.anchor) : viewMode == 2 ? model.anchor : navigationStart
  return (0..<(viewMode == 2 ? 1 : weekly ? 7 : 30)).compactMap { model.cal.date(byAdding:.day,value:$0,to:base) }
 }
 @State private var edit: EditItem?
 @State private var noteItem: EditItem?
 @State private var selectedDate = Date()
 @State private var datePicker = false
 var body: some View {
  NavigationStack {
   VStack(spacing:6) {
    headerBar
    Button { showTasks = true } label: { Label("Aufgaben",systemImage:"checklist").font(.subheadline.weight(.medium)) }.buttonStyle(.bordered).frame(maxWidth:.infinity)
    if tickerSide != "O" { nextEventTicker }
    if searchTerm.isEmpty { calendarNavigation }
    if !model.error.isEmpty { Text(model.error).foregroundStyle(.red).font(.footnote) }
    HStack(spacing:8) {
     TextField("Termine suchen …",text:Binding(get:{query},set:{ value in
      let wasSearching = !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
      query = value
      if wasSearching && value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { returnToToday() }
     })).textFieldStyle(.roundedBorder)
      .disabled(activeShortcutTerm != nil)
     ForEach(0..<3,id:\.self) { index in
      if !quickTerms[index].isEmpty && !quickSymbols[index].isEmpty {
       quickSearchButton(index)
      }
     }
    }.padding(.horizontal)
    if let term = activeShortcutTerm {
     Text("\(term)-Termine · nächste 12 Monate").font(.subheadline.weight(.semibold))
    }
    Button { returnToToday() } label: {
     Label("Heute", systemImage: "calendar").font(.subheadline.weight(.medium))
      .padding(.horizontal, 16)
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.regular)
    .clipShape(Capsule())
    .frame(maxWidth: .infinity)
    if continuousDayMode { continuousDayScroll.id(dailyScrollGeneration) } else {
    ScrollViewReader { proxy in
    ScrollView { LazyVStack(spacing:8) {
     if viewMode == 2 && searchTerm.isEmpty { monthGrid() }
     if weekly && searchTerm.isEmpty {
      let past = visibleDates.filter { $0 < model.cal.startOfDay(for:Date()) }
      if !past.isEmpty { DisclosureGroup("Vergangene Tage",isExpanded:$pastExpanded) { ForEach(past,id:\.self) { date in daySection(date) } }.font(.caption).padding(6) }
      ForEach(visibleDates.filter { $0 >= model.cal.startOfDay(for:Date()) },id:\.self) { date in daySection(date) }
     } else {
      ForEach(visibleDates,id:\.self) { date in daySection(date) }
      if !searchTerm.isEmpty && visibleDates.isEmpty { Text("Keine passenden Termine").foregroundStyle(.secondary).padding() }
     }
    }.padding(.horizontal,10) }
    .refreshable { model.reload(refreshSources:true) }
    .onChange(of:scrollTarget) { _,target in if let target { proxy.scrollTo(target,anchor:.top) } }
    }
    }
   }
   .toolbar(.hidden,for:.navigationBar)
   .sheet(isPresented:$settings) { NavigationStack { List { Section("Nächster Termin – Laufband") { Picker("Kalenderspalte",selection:$tickerSide) { Text("Links").tag("L"); Text("Rechts").tag("R"); Text("Aus").tag("O") }.pickerStyle(.segmented); Text("Zeigt den nächsten Termin mit Uhrzeit aus der gewählten Spalte. Ganztägige Termine werden nicht berücksichtigt.").font(.caption).foregroundStyle(.secondary) }; Section("Schnellsuche") { QuickSearchSetting(number:1,term:$quickTerm1,symbol:$quickSymbol1); QuickSearchSetting(number:2,term:$quickTerm2,symbol:$quickSymbol2); QuickSearchSetting(number:3,term:$quickTerm3,symbol:$quickSymbol3); Text("Wähle für bis zu drei Schnellsuchen ein Symbol und einen Suchbegriff. Nur vollständig eingerichtete Suchsymbole werden angezeigt.").font(.caption).foregroundStyle(.secondary) }; Section("Erinnerungen") { Toggle("30 Minuten vorher",isOn:Binding(get:{model.remindersEnabled},set:{model.setReminders($0)})); Text(model.reminderStatus).font(.caption).foregroundStyle(.secondary) }; Section("Kalender") { ForEach(model.calendars,id:\.calendarIdentifier) { c in VStack(alignment:.leading) { Text(c.title); Picker("Spalte",selection:Binding(get:{model.place(c)},set:{model.set(c,$0)})) { Text("Links").tag("L"); Text("Rechts").tag("R"); Text("Aus").tag("O") }.pickerStyle(.segmented) } } } }.navigationTitle("Einstellungen").toolbar { ToolbarItem(placement:.topBarLeading) { Button { calendarName = ""; newCalendar = true } label: { Image(systemName:"plus") }.accessibilityLabel("Kalender hinzufügen") }; ToolbarItem(placement:.topBarTrailing) { Button("Fertig") { settings = false } } }.alert("Neuer Kalender",isPresented:$newCalendar) { TextField("Kalendername",text:$calendarName); Button("Abbrechen",role:.cancel) {}; Button("Erstellen") { addCalendar() } } } }
   .sheet(isPresented:$showTasks) { PrivateTasksView() }
   .sheet(isPresented:$datePicker) { NavigationStack { DatePicker("Datum",selection:$selectedDate,displayedComponents:.date).datePickerStyle(.graphical).padding().navigationTitle("Datum auswählen").toolbar { Button("Fertig") { jump(to:selectedDate); datePicker = false } } } }
   .sheet(item:$edit,onDismiss:{model.reload(refreshSources:true)}) { item in
    EventEditor(store:model.store,event:item.event,onFinish:{ edit = nil })
   }
   .sheet(item:$noteItem,onDismiss:{model.reload()}) { item in EventNotes(store:model.store,event:item.event) }
   .onChange(of:quickTerms) { _,terms in if let index = activeQuickSearch, terms[index].isEmpty { returnToToday() } }
   .onChange(of:quickSymbols) { _,symbols in if let index = activeQuickSearch, symbols[index].isEmpty { returnToToday() } }
   .task { await model.start(); returnToToday() }
   .onChange(of:phase) { _,value in if value == .active && edit == nil && noteItem == nil { model.reload(refreshSources:true) } }
   .onReceive(NotificationCenter.default.publisher(for:.EKEventStoreChanged).receive(on:RunLoop.main)) { _ in
    if edit == nil && noteItem == nil { model.reload() }
   }
   .task(id: phase == .active && edit == nil && noteItem == nil) {
    guard phase == .active && edit == nil && noteItem == nil else { return }
    while !Task.isCancelled {
     do { try await Task.sleep(for:.seconds(20)) } catch { return }
     guard !Task.isCancelled else { return }
     model.reload(refreshSources:true)
    }
   }
  }
 }
 private var nextEventTicker: some View {
  TimelineView(.periodic(from:.now,by:1)) { context in
   if let event = model.nextTickerEvent(side:tickerSide,now:context.date) {
    let date = event.startDate.formatted(.dateTime.weekday(.abbreviated).day().month(.defaultDigits).hour().minute().locale(Locale(identifier:"de_CH")))
    let text = "\(date) · \(event.title ?? "Ohne Titel")"
    Button { noteItem = EditItem(event:event) } label: {
     NextEventMarquee(text:text)
    }.buttonStyle(.plain).accessibilityLabel(text)
   } else {
    Text("Kein bevorstehender Termin in dieser Spalte").font(.caption)
     .frame(maxWidth:.infinity,minHeight:30)
     .foregroundStyle(.secondary)
   }
  }.padding(.horizontal,10)
 }
 private func quickSearchButton(_ index:Int) -> some View {
  let selected = activeQuickSearch == index
  return Button {
   if selected { returnToToday() }
   else { query = ""; activeQuickSearch = index }
  } label: {
   Text(quickSymbols[index]).font(.title2).frame(width:36,height:44)
    .background(selected ? Color.green.opacity(0.25) : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:12))
    .overlay { RoundedRectangle(cornerRadius:12).strokeBorder(selected ? Color.green : Color.gray.opacity(0.25),lineWidth:selected ? 2 : 1) }
  }.buttonStyle(.plain)
   .accessibilityLabel(selected ? "\(quickTerms[index])-Suche schliessen" : "\(quickTerms[index])-Termine anzeigen")
   .accessibilityAddTraits(selected ? .isSelected : [])
 }
 private var continuousDayScroll: some View {
  ScrollViewReader { proxy in
  ScrollView {
   LazyVStack(spacing:8) {
    ForEach(dailyDates,id:\.self) { date in daySection(date) }
   }.scrollTargetLayout().padding(.horizontal,10)
  }
  .scrollPosition(id:$dailyPosition,anchor:.top)
  .task(id:dailyScrollGeneration) {
   guard restoringToday else { return }
   let today = model.cal.startOfDay(for:Date())
   do {
    try await Task.sleep(for:.milliseconds(100))
    guard !Task.isCancelled else { return }
    proxy.scrollTo(today,anchor:.top)
    dailyPosition = today
    try await Task.sleep(for:.milliseconds(150))
    guard !Task.isCancelled else { return }
    proxy.scrollTo(today,anchor:.top)
    dailyPosition = today
    restoringToday = false
   } catch { }
  }
  .refreshable { model.reload(refreshSources:true) }
  .onChange(of:dailyPosition) { _,position in
   guard !restoringToday, continuousDayMode, let date = position, date >= dailyFirst, date <= dailyLast else { return }
   if let distance = model.cal.dateComponents([.day],from:dailyFirst,to:date).day, distance <= 8,
      let earlier = model.cal.date(byAdding:.day,value:-35,to:dailyFirst) {
    dailyFirst = earlier
   }
   if let distance = model.cal.dateComponents([.day],from:date,to:dailyLast).day, distance <= 8,
      let later = model.cal.date(byAdding:.day,value:35,to:dailyLast) {
    dailyLast = later
   }
   model.anchor = date
   if date < navigationStart || date > navigationEnd { navigationStart = date }
   model.ensureCoverage(around:date)
  }
  }
 }
 private func resetDailyWindow(around date:Date) {
  if let first = model.cal.date(byAdding:.day,value:-35,to:date),
     let last = model.cal.date(byAdding:.day,value:35,to:date) {
   dailyFirst = first
   dailyLast = last
   dailyPosition = date
  }
 }
 private func setViewMode(_ mode:Int) {
  if mode == 0 { resetDailyWindow(around:model.anchor) }
  viewMode = mode
  pastExpanded = false
 }
 private func returnToToday() {
  restoringToday = true
  let today = model.cal.startOfDay(for:Date())
  viewMode = 0
  navigationStart = today
  model.anchor = today
  pastExpanded = false
  scrollTarget = nil
  resetDailyWindow(around:today)
  dailyScrollGeneration += 1
  query = ""
  activeQuickSearch = nil
  model.ensureCoverage(around:today)
 }
 func jump(to date:Date) {
  let day = model.cal.startOfDay(for:date)
  query = ""
  activeQuickSearch = nil
  navigationStart = day
  model.anchor = day
  pastExpanded = false
  model.reload()
  if viewMode == 0 { resetDailyWindow(around:day) }
  scrollTarget = day
 }
 func navigate(_ direction:Int) {
  if viewMode == 2 { jump(to:model.cal.date(byAdding:.month,value:direction,to:model.anchor)!) }
  else { jump(to:model.cal.date(byAdding:.day,value:direction*7,to:navigationStart)!) }
 }
 func headerAction(_ text:String, selected:Bool = false, action:@escaping () -> Void) -> some View {
  Button(action:action) {
   Text(text).font(.system(size:12,weight:.medium)).lineLimit(1).minimumScaleFactor(0.65)
    .padding(.horizontal,6).padding(.vertical,9)
    .background(Color.white.opacity(selected ? 0.35 : 0.16),in:RoundedRectangle(cornerRadius:11))
    .overlay { RoundedRectangle(cornerRadius:11).strokeBorder(Color.white.opacity(0.42),lineWidth:1) }
  }.buttonStyle(.plain)
 }
 var headerBar: some View {
  HStack(spacing:4) {
   HeaderCalendar()
   Text("MyAgenda").font(.system(size:21,weight:.bold)).lineLimit(1).minimumScaleFactor(0.7)
   Spacer(minLength:0)
   headerAction("＋") { createEvent(model.anchor) }.accessibilityLabel("Neuer Termin")
   headerAction("Woche",selected:weekly) { setViewMode(weekly ? 0 : 1) }
   headerAction("Monat",selected:viewMode == 2) { setViewMode(viewMode == 2 ? 0 : 2) }
   headerAction("⚙ Einstellungen") { settings = true }
  }.foregroundStyle(.white).padding(10)
   .background(LinearGradient(colors:[Color.blue,navy],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:20))
   .padding(.horizontal,10)
 }
 var calendarNavigation: some View {
  let year = model.cal.component(.year,from:navigationStart)
  let month = model.cal.component(.month,from:navigationStart)
  let labels = ["Jan","Feb","Mär","Apr","Mai","Jun","Jul","Aug","Sep","Okt","Nov","Dez"]
  let weekdays = ["So","Mo","Di","Mi","Do","Fr","Sa"]
  return VStack(spacing:5) {
   LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:6),spacing:4) {
    ForEach(yearChoices,id:\.self) { y in
     Button { if let d = model.cal.date(from:DateComponents(year:y,month:month,day:1)) { jump(to:d) } } label: {
      Text(String(y)).font(.system(size:12,weight:.bold)).frame(maxWidth:.infinity,minHeight:30)
       .foregroundStyle(year == y ? Color.white : Color.primary)
       .background(year == y ? navy : navy.opacity(0.09),in:RoundedRectangle(cornerRadius:7))
       .overlay { RoundedRectangle(cornerRadius:7).strokeBorder(navy.opacity(0.25),lineWidth:1) }
     }.buttonStyle(.plain)
    }
   }
   LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:6),spacing:4) {
    ForEach(1...12,id:\.self) { m in
     Button { if let d = model.cal.date(from:DateComponents(year:year,month:m,day:1)) { jump(to:d) } } label: {
      Text(labels[m-1]).font(.system(size:12,weight:.medium)).frame(maxWidth:.infinity,minHeight:27)
       .foregroundStyle(m == month ? Color.white : Color.blue)
       .background(m == month ? monthBlue : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:11))
       .overlay { RoundedRectangle(cornerRadius:11).strokeBorder(Color.gray.opacity(0.22),lineWidth:1) }
     }.buttonStyle(.plain)
    }
   }
   HStack(spacing:3) {
    dayNavigationArrow(-1)
    ForEach(0..<7,id:\.self) { offset in
     let date = model.cal.date(byAdding:.day,value:offset,to:navigationStart)!
     let isToday = model.cal.isDateInToday(date)
     let selected = model.cal.isDate(date,inSameDayAs:model.anchor)
     Button {
      if weekly || viewMode == 2 { viewMode = 0 }
      model.anchor = date
      model.reload()
      if date < dailyFirst || date > dailyLast { resetDailyWindow(around:date) }
      else { dailyPosition = date }
      scrollTarget = nil
      DispatchQueue.main.async { scrollTarget = date }
     } label: {
      VStack(spacing:1) {
       Text(weekdays[model.cal.component(.weekday,from:date)-1])
       Text(String(model.cal.component(.day,from:date))+".")
      }.font(.system(size:12,weight:isToday ? .bold : .medium))
       .frame(maxWidth:.infinity,minHeight:37)
       .foregroundStyle(isToday || selected ? Color.white : Color.primary)
       .background(isToday ? todayGreen : selected ? monthBlue : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:10))
       .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(Color.gray.opacity(0.25),lineWidth:1) }
     }.buttonStyle(.plain).accessibilityLabel(date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier:"de_CH"))))
    }
    dayNavigationArrow(1)
   }
  }.padding(.horizontal,10)
 }
 private func dayNavigationArrow(_ direction:Int) -> some View {
  Button { navigate(direction) } label: {
   Image(systemName:direction < 0 ? "chevron.left" : "chevron.right")
    .font(.system(size:15,weight:.semibold))
    .foregroundStyle(Color.blue)
    .frame(width:24,height:37)
    .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:8))
  }.buttonStyle(.plain)
   .accessibilityLabel(direction < 0 ? "Vorheriger Zeitraum" : "Nächster Zeitraum")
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
   HStack { Text(first.formatted(.dateTime.month(.wide).year().locale(Locale(identifier:"de_CH")))).font(.headline); Spacer(); Button("Fertig") { setViewMode(0) } }
   LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:3),count:7),spacing:4) {
    ForEach(["Mo","Di","Mi","Do","Fr","Sa","So"],id:\.self) { label in Text(label).font(.caption2).foregroundStyle(.secondary) }
    ForEach(0..<42,id:\.self) { offset in
     let date = model.cal.date(byAdding:.day,value:offset,to:base)!
     let items = model.items(date,"L",query) + model.items(date,"R",query)
     let selected = model.cal.isDate(date,inSameDayAs:model.anchor)
      Button { jump(to:date) } label: {
       MonthDayCell(day: model.cal.component(.day,from:date),
                    colors: items.prefix(4).map { Color(cgColor:$0.calendar.cgColor) },
                    selected: selected,
                    inMonth: model.cal.isDate(date,equalTo:first,toGranularity:.month),
                    today: model.cal.isDateInToday(date))
      }.buttonStyle(.plain).accessibilityLabel(date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier:"de_CH")))+", "+String(items.count)+" Termine")
    }
   }
  }.padding(8).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:10))
 }
 func daySection(_ date:Date) -> some View {
  VStack(alignment:.leading,spacing:4) {
   HStack { Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier:"de_CH")))).font(.headline); Spacer(); Button { createEvent(date) } label: { Image(systemName:"plus.circle") }.accessibilityLabel("Termin an diesem Tag erstellen") }.padding(8).foregroundStyle(.white).background(model.cal.isDateInToday(date) ? Color.teal : Color.blue,in:RoundedRectangle(cornerRadius:9))
   HStack(alignment:.top,spacing:6) { column(date,"L"); column(date,"R") }
  }.id(date)
 }
 func column(_ date:Date,_ side:String) -> some View {
  let items = model.items(date,side,searchTerm)
  let allDay = items.filter(\.isAllDay)
  let timed = items.filter { !$0.isAllDay }
  return VStack(spacing:4) {
   ForEach(Array(allDay.enumerated()),id:\.offset) { _,event in EventCard(event:event,compact:weekly,onEdit:{edit = EditItem(event:event)},onNotes:{noteItem = EditItem(event:event)}) }
   if !allDay.isEmpty && !timed.isEmpty { Rectangle().fill(Color.red.opacity(0.9)).frame(height:2).padding(.vertical,3) }
   ForEach(Array(timed.enumerated()),id:\.offset) { _,event in EventCard(event:event,compact:weekly,onEdit:{edit = EditItem(event:event)},onNotes:{noteItem = EditItem(event:event)}) }
  }.frame(maxWidth:.infinity,alignment:.topLeading)
 }
}
private struct QuickSearchSetting: View {
 let number: Int
 @Binding var term: String
 @Binding var symbol: String
 private let choices = ["🎾","⚽️","🏋️","🚴","🏃","🏠","💼","📚","🎓","👨‍👩‍👧‍👦","❤️","⭐️","🎂","✈️","🚗","🩺","🎵","🍽️","📅","🛒","🐶","☕️"]
 var body: some View {
  VStack(alignment:.leading,spacing:8) {
   Text("Suchsymbol \(number)").font(.subheadline.weight(.semibold))
   HStack {
    Menu {
     ForEach(choices,id:\.self) { choice in
      Button(choice) { symbol = choice }
     }
    } label: {
     Text(symbol.isEmpty ? "➕" : String(symbol.prefix(1))).font(.title2).frame(width:44,height:44)
    }.accessibilityLabel("Symbol \(number) auswählen")
    TextField("Suchbegriff",text:$term).textFieldStyle(.roundedBorder)
   }
   TextField("Eigenes Symbol (Emoji)",text:Binding(get:{symbol},set:{symbol = String($0.prefix(1))}))
    .textFieldStyle(.roundedBorder)
  }
 }
}
private struct MonthDayCell: View {
 let day: Int
 let colors: [Color]
 let selected: Bool
 let inMonth: Bool
 let today: Bool
 private var textColor: Color {
  if selected { return .white }
  return inMonth ? .primary : .secondary
 }
 private var fillColor: Color {
  if selected { return .blue }
  return today ? Color.teal.opacity(0.2) : .clear
 }
 private var dots: some View {
  HStack(spacing:2) {
   ForEach(colors.indices,id:\.self) { index in
    Circle().fill(colors[index]).frame(width:4,height:4)
   }
  }.frame(height:5)
 }
 var body: some View {
  VStack(spacing:3) {
   Text(String(day)).font(.caption).fontWeight(selected ? .bold : .regular)
   dots
  }
  .frame(maxWidth:.infinity,minHeight:35)
  .foregroundStyle(textColor)
  .background(fillColor,in:RoundedRectangle(cornerRadius:6))
 }
}
struct EventCard: View {
 let event: EKEvent
 let compact: Bool
 let onEdit: () -> Void
 let onNotes: () -> Void
 @State private var expanded = false
 private var hasNotes: Bool { !(event.notes ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
 private var editable: Bool { event.calendar.allowsContentModifications }
 private var showTime: Bool { !event.isAllDay || !compact || expanded }
 private var timeText: String {
  if event.isAllDay { return "Ganztägig" }
  let start = event.startDate.formatted(date:.omitted,time:.shortened)
  return compact ? start : start+" – "+event.endDate.formatted(date:.omitted,time:.shortened)
 }
 private var controls: some View {
  HStack(spacing:3) {
   if hasNotes { Image(systemName:"note.text").font(.caption2).accessibilityLabel("Notizen vorhanden") }
   if compact {
    Button { expanded.toggle() } label: { Image(systemName:expanded ? "chevron.up" : "chevron.down").font(.caption2).frame(width:22,height:22).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Termindetails")
   }
   if editable {
    Button(action:onEdit) { Image(systemName:"pencil").font(.caption2).frame(width:24,height:24).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Termin bearbeiten")
   }
  }
 }
 var body: some View {
  TimelineView(.periodic(from:.now,by:30)) { context in
   let past = event.endDate <= context.date
   let live = !event.isAllDay && event.startDate <= context.date && !past
   VStack(alignment:.leading,spacing:1) {
    HStack(alignment:.top,spacing:3) {
     if showTime {
      Text(timeText).font(.caption2).fixedSize(horizontal:false,vertical:true)
     } else {
      Text(event.title ?? "Ohne Titel").font(.caption).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
     }
     Spacer(minLength:0)
     controls
    }
    if showTime { Text(event.title ?? "Ohne Titel").font(compact ? .caption : .subheadline).fontWeight(.medium) }
    if (!compact || expanded),let location = event.location,!location.isEmpty { Label(location,systemImage:"mappin").font(.caption2) }
    if compact && expanded && !event.isAllDay { Text(event.endDate.formatted(date:.omitted,time:.shortened)).font(.caption2) }
    if live && !compact { Text("Läuft jetzt").font(.caption2).foregroundStyle(.orange) }
   }.padding(.horizontal,7).padding(.vertical,3).frame(maxWidth:.infinity,alignment:.leading)
    .foregroundStyle(past ? Color.secondary : Color.primary)
    .background(live ? Color.orange.opacity(0.15) : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:7))
    .overlay(alignment:.leading) { RoundedRectangle(cornerRadius:2).fill(past ? Color.gray.opacity(0.4) : Color(cgColor:event.calendar.cgColor)).frame(width:3) }
    .contentShape(Rectangle()).onTapGesture(perform:onNotes)
  }
 }
}
private struct EventNotes: View {
 let store: EKEventStore
 let event: EKEvent
 @Environment(\.dismiss) private var dismiss
 @Environment(\.openURL) private var openURL
 @State private var showNavigation = false
 @State private var navigationError = false
 @State private var hereAddressCopied = false
 @State private var draft: String
 @State private var savedNotes: String
 @State private var error = ""
 @State private var confirmDiscard = false
 init(store: EKEventStore, event: EKEvent) {
  self.store = store
  self.event = event
  let notes = event.notes ?? ""
  _draft = State(initialValue:notes)
  _savedNotes = State(initialValue:notes)
 }
 private var writable: Bool { event.calendar.allowsContentModifications }
 private var destination: String { (event.location ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
 var body: some View {
  NavigationStack {
   VStack(alignment:.leading,spacing:12) {
    Text(event.title ?? "Ohne Titel").font(.headline)
    Text(event.startDate.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier:"de_CH")))).font(.subheadline).foregroundStyle(.secondary)
    if !event.isAllDay {
     Text(event.startDate.formatted(date:.omitted,time:.shortened)+" – "+event.endDate.formatted(date:.omitted,time:.shortened)).font(.subheadline).foregroundStyle(.secondary)
    }
    if !destination.isEmpty {
     Text(destination).font(.subheadline).foregroundStyle(.secondary)
    }
    Button { showNavigation = true } label: {
     Label("Navigieren",systemImage:"location.fill").frame(maxWidth:.infinity)
    }.buttonStyle(.borderedProminent).disabled(destination.isEmpty)
    if destination.isEmpty { Text("Kein Ort im Termin hinterlegt.").font(.caption).foregroundStyle(.secondary) }
    if !writable { Label("Dieser Kalender erlaubt keine Änderungen.",systemImage:"lock").font(.footnote).foregroundStyle(.secondary) }
    ZStack(alignment:.topLeading) {
     if draft.isEmpty { Text(writable ? "Notizen zum Termin eingeben …" : "Keine Notizen vorhanden").foregroundStyle(.secondary).padding(10).allowsHitTesting(false) }
     TextEditor(text:$draft).scrollContentBackground(.hidden).padding(4).disabled(!writable)
    }.background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:10))
    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
    Text("Notizen werden im Kalendertermin gespeichert. Bei geteilten Kalendern können berechtigte Personen sie sehen.").font(.caption).foregroundStyle(.secondary)
   }.padding().navigationTitle("Notizen").navigationBarTitleDisplayMode(.inline)
    .toolbar {
     ToolbarItem(placement:.cancellationAction) { Button(draft == savedNotes ? "Schliessen" : "Abbrechen") { if draft == savedNotes { dismiss() } else { confirmDiscard = true } } }
     if writable { ToolbarItem(placement:.confirmationAction) { Button("Speichern") { save() }.disabled(draft == savedNotes) } }
    }
    .confirmationDialog("Mit welcher App navigieren?",isPresented:$showNavigation,titleVisibility:.visible) {
     Button("Apple Karten") { navigateWith("https://maps.apple.com/",[URLQueryItem(name:"daddr",value:destination)]) }
     Button("Google Maps") { navigateWith("https://www.google.com/maps/dir/",[URLQueryItem(name:"api",value:"1"),URLQueryItem(name:"destination",value:destination),URLQueryItem(name:"dir_action",value:"navigate")]) }
     Button("Waze") { navigateWith("https://waze.com/ul",[URLQueryItem(name:"q",value:destination),URLQueryItem(name:"navigate",value:"yes")]) }
     Button("HERE WeGo") { Task { await navigateHere() } }
     Button("Abbrechen",role:.cancel) {}
    } message: { Text(destination) }
    .alert("Navigation konnte nicht geöffnet werden",isPresented:$navigationError) { Button("OK",role:.cancel) {} }
    .alert("Ziel nicht eindeutig gefunden",isPresented:$hereAddressCopied) {
     Button("HERE WeGo öffnen") { navigateWith("https://wego.here.com/",[]) }
     Button("Abbrechen",role:.cancel) {}
    } message: { Text("Der Terminort wurde kopiert. Du kannst ihn in HERE WeGo ins Suchfeld einfügen.") }
    .confirmationDialog("Änderungen verwerfen?",isPresented:$confirmDiscard,titleVisibility:.visible) {
     Button("Verwerfen",role:.destructive) { dismiss() }
     Button("Weiter bearbeiten",role:.cancel) {}
    }
  }.interactiveDismissDisabled(draft != savedNotes)
 }
 @MainActor private func navigateHere() async {
  guard !destination.isEmpty else { return }
  var coordinate: CLLocationCoordinate2D?
  if let location = event.structuredLocation?.geoLocation {
   coordinate = location.coordinate
  } else {
   let request = MKLocalSearch.Request()
   request.naturalLanguageQuery = destination
   do {
    let response = try await MKLocalSearch(request:request).start()
    if response.mapItems.count == 1 {
     coordinate = response.mapItems.first?.placemark.coordinate
    }
   } catch {}
  }
  guard let coordinate, CLLocationCoordinate2DIsValid(coordinate) else {
   UIPasteboard.general.string = destination
   hereAddressCopied = true
   return
  }
  let base = "https://share.here.com/r/mylocation/\(coordinate.latitude),\(coordinate.longitude)"
  navigateWith(base,[URLQueryItem(name:"m",value:"d")])
 }
 private func navigateWith(_ base:String,_ items:[URLQueryItem]) {
  guard !destination.isEmpty, var components = URLComponents(string:base) else { return }
  components.queryItems = items
  guard let url = components.url else { navigationError = true; return }
  openURL(url) { accepted in if !accepted { navigationError = true } }
 }
 private func save() {
  guard writable else { return }
  let start = event.startDate!
  let end = event.endDate!
  let calendar = event.calendar!
  let identifier = event.calendarItemIdentifier
  let predicate = store.predicateForEvents(withStart:start.addingTimeInterval(-1),end:max(end,start.addingTimeInterval(1)),calendars:[calendar])
  guard let current = store.events(matching:predicate).first(where: { $0.calendarItemIdentifier == identifier && $0.startDate == start }) else {
   error = "Der Termin wurde geändert oder gelöscht. Bitte öffne ihn erneut."
   return
  }
  guard (current.notes ?? "") == savedNotes else {
   error = "Die Notizen wurden zwischenzeitlich geändert. Bitte kopiere deinen Text und öffne den Termin erneut."
   return
  }
  current.notes = draft.isEmpty ? nil : draft
  do {
   try store.save(current,span:.thisEvent,commit:true)
   savedNotes = draft
   dismiss()
  } catch {
   current.notes = savedNotes.isEmpty ? nil : savedNotes
   self.error = error.localizedDescription
  }
 }
}
struct EditItem: Identifiable { let id = UUID(); let event:EKEvent }
struct EventEditor: UIViewControllerRepresentable {
 let store: EKEventStore
 let event: EKEvent
 let onFinish: () -> Void
 func makeUIViewController(context:Context) -> EKEventEditViewController {
  let vc = EKEventEditViewController()
  vc.eventStore = store
  vc.event = event
  vc.editViewDelegate = context.coordinator
  return vc
 }
 func updateUIViewController(_ vc:EKEventEditViewController,context:Context) {
  context.coordinator.onFinish = onFinish
 }
 func makeCoordinator() -> Coordinator { Coordinator(onFinish:onFinish) }
 class Coordinator:NSObject,EKEventEditViewDelegate {
  var onFinish: () -> Void
  private var finished = false
  init(onFinish:@escaping () -> Void) { self.onFinish = onFinish }
  func eventEditViewController(_ controller:EKEventEditViewController,didCompleteWith action:EKEventEditViewAction) {
   guard !finished else { return }
   finished = true
   DispatchQueue.main.async { self.onFinish() }
  }
 }
}

private struct PrivateTasksView: View {
 @Environment(\.dismiss) private var dismiss
 @Environment(\.scenePhase) private var phase
 @State private var store = EKEventStore()
 @AppStorage("privateReminderListID") private var listID = ""
 @State private var lists: [EKCalendar] = []
 @State private var tasks: [EKReminder] = []
 @State private var draft = ""
 @State private var error = ""
 @State private var allowed = false
 @State private var loading = false
 @State private var generation = UUID()
 @State private var showCompleted = false
 private var selected: EKCalendar? { lists.first { $0.calendarIdentifier == listID } }
 var body: some View {
  NavigationStack {
   List {
    if !allowed {
     Section {
      Text("Erlaube MyAgenda den Zugriff auf Apple Erinnerungen.").font(.subheadline)
      Button("Zugriff erlauben") { Task { await connect() } }
     }
    } else {
     Section("Private Aufgabenliste") {
      Picker("Liste",selection:$listID) {
       Text("Bitte auswählen").tag("")
       ForEach(lists,id:\.calendarIdentifier) { list in
        Text(list.title+" · "+list.source.title).tag(list.calendarIdentifier)
       }
      }
      Text("Wähle bewusst eine private iCloud-Liste. MyAgenda verändert nur die ausgewählte Liste. Aufgaben in geteilten Listen können andere Berechtigte sehen.").font(.caption).foregroundStyle(.secondary)
     }
     if let list = selected {
      if list.allowsContentModifications {
       Section("Neue Aufgabe") {
        HStack {
         TextField("Aufgabe eingeben …",text:$draft).onSubmit { addTask() }
         Button { addTask() } label: { Image(systemName:"plus.circle.fill").font(.title2) }
          .buttonStyle(.borderless).disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
          .accessibilityLabel("Aufgabe hinzufügen")
        }
       }
      }
      Section("Offen") {
       if loading { ProgressView() }
       else if tasks.filter({ !$0.isCompleted }).isEmpty { Text("Keine offenen Aufgaben").foregroundStyle(.secondary) }
       ForEach(tasks.filter { !$0.isCompleted },id:\.calendarItemIdentifier) { task in taskRow(task,writable:list.allowsContentModifications) }
      }
      Section {
       Toggle("Erledigte Aufgaben anzeigen",isOn:$showCompleted)
       if showCompleted {
        ForEach(tasks.filter { $0.isCompleted },id:\.calendarItemIdentifier) { task in taskRow(task,writable:list.allowsContentModifications) }
       }
      }
     }
    }
    if !error.isEmpty { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
   }
   .navigationTitle("Meine Aufgaben")
   .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Fertig") { dismiss() } } }
   .refreshable { refresh() }
   .task { await connect() }
   .onChange(of:listID) { _,_ in draft = ""; refresh() }
   .onChange(of:phase) { _,value in if value == .active { refresh() } }
   .onReceive(NotificationCenter.default.publisher(for:.EKEventStoreChanged).receive(on:RunLoop.main)) { _ in refresh() }
  }
 }
 private func taskRow(_ task:EKReminder,writable:Bool) -> some View {
  Button { toggle(task) } label: {
   HStack(alignment:.top,spacing:10) {
    Image(systemName:task.isCompleted ? "checkmark.circle.fill" : "circle").foregroundStyle(task.isCompleted ? Color.green : Color.blue)
    VStack(alignment:.leading,spacing:3) {
     Text(task.title ?? "Ohne Titel").strikethrough(task.isCompleted).foregroundStyle(Color.primary)
     if let due = task.dueDateComponents?.date {
      Text(due.formatted(.dateTime.day().month().year().locale(Locale(identifier:"de_CH")))).font(.caption).foregroundStyle(.secondary)
     }
    }
    Spacer()
   }.contentShape(Rectangle())
  }.buttonStyle(.plain).disabled(!writable)
   .accessibilityLabel((task.title ?? "Aufgabe") + (task.isCompleted ? ", erledigt" : ", offen"))
 }
 @MainActor private func connect() async {
  do {
   if EKEventStore.authorizationStatus(for:.reminder) == .fullAccess { allowed = true }
   else { allowed = try await store.requestFullAccessToReminders() }
   if allowed { error = ""; refresh() }
   else { error = "Aktiviere den Zugriff unter iPhone-Einstellungen → Datenschutz & Sicherheit → Erinnerungen." }
  } catch { self.error = error.localizedDescription }
 }
 private func refresh() {
  generation = UUID()
  let token = generation
  allowed = EKEventStore.authorizationStatus(for:.reminder) == .fullAccess
  guard allowed else { lists = []; tasks = []; loading = false; return }
  lists = store.calendars(for:.reminder).sorted { ($0.source.title+$0.title).localizedStandardCompare($1.source.title+$1.title) == .orderedAscending }
  guard let list = selected else { tasks = []; loading = false; return }
  loading = true
  let predicate = store.predicateForReminders(in:[list])
  store.fetchReminders(matching:predicate) { result in
   DispatchQueue.main.async {
    guard generation == token else { return }
    loading = false
    if let result { tasks = result }
    else { tasks = []; error = "Aufgaben konnten nicht geladen werden." }
   }
  }
 }
 private func addTask() {
  let title = draft.trimmingCharacters(in:.whitespacesAndNewlines)
  guard let list = selected, list.allowsContentModifications, !title.isEmpty else { return }
  let task = EKReminder(eventStore:store)
  task.calendar = list
  task.title = title
  do { try store.save(task,commit:true); draft = ""; error = ""; refresh() }
  catch { self.error = error.localizedDescription }
 }
 private func toggle(_ task:EKReminder) {
  guard let list = selected, list.allowsContentModifications,
        let current = store.calendarItem(withIdentifier:task.calendarItemIdentifier) as? EKReminder,
        current.calendar.calendarIdentifier == list.calendarIdentifier else { refresh(); return }
  current.isCompleted.toggle()
  current.completionDate = current.isCompleted ? Date() : nil
  do { try store.save(current,commit:true); error = ""; refresh() }
  catch { self.error = error.localizedDescription; refresh() }
 }
}
