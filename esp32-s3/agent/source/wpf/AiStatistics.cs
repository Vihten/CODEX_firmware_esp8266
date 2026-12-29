using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace OfficeChat {
    partial class ChatApp {
        // No transcript or token database access on the dispatcher. Only the small
        // authenticated roster snapshot is needed to build both surfaces.
        sealed class AiUsage {
            public string Id, Name;
            public long Codex=-1, Claude=-1, TotalCodex=-1, TotalClaude=-1;
            public int LimitCodex=-1, LimitClaude=-1;
            public long Stamp, TokenStamp;
            public bool Offline, HasOlder;
            public bool SavedCodex, SavedClaude;
            public bool SavedWeek(int service) {
                return service==1 ? SavedCodex : service==2 ? SavedClaude : SavedCodex || SavedClaude;
            }
            public bool Cached { get { return Offline || HasOlder; } }
            public long Value(int service, bool lifetime=false) {
                long a=lifetime ? TotalCodex : Codex, b=lifetime ? TotalClaude : Claude;
                if(service==1) return a;
                if(service==2) return b;
                return a<0 && b<0 ? -1 : Math.Max(a,0)+Math.Max(b,0);
            }
            public bool Partial(bool total) {
                return total ? (TotalCodex<0)!=(TotalClaude<0) : (Codex<0)!=(Claude<0);
            }
        }
        static readonly TimeZoneInfo KyivZone=TimeZoneInfo.FindSystemTimeZoneById("FLE Standard Time");
        static DateTime AiMonday(DateTimeOffset now) {
            var day=TimeZoneInfo.ConvertTime(now,KyivZone).Date;
            return day.AddDays(-(((int)day.DayOfWeek+6)%7));
        }
        static string TokenCount(long value) {
            return value<0 ? "—" : value.ToString("N0",CultureInfo.InvariantCulture).Replace(",","\u00a0");
        }
        List<AiUsage> AiUsers() { return AiUsers(liveComposerRoster); }
        static List<AiUsage> AiUsers(IEnumerable<Dictionary<string,object>> seats) {
            var now=DateTimeOffset.UtcNow;
            var week=AiMonday(now).ToString("yyyyMMdd",CultureInfo.InvariantCulture);
            var users=new List<AiUsage>();
            foreach(var seat in seats) {
                var id=Detail(seat,"id");
                if(!IsPeerId(id)) continue;
                var item=new AiUsage {Id=id,Name=Detail(seat,"name")};
                users.Add(item);
                string[] fields=Detail(seat,"ai_stats").Split(',');
                if(fields.Length!=8) continue;
                var n=new long[8];
                bool valid=true;
                for(int i=0;i<8;i++) {
                    if(!Int64.TryParse(fields[i],NumberStyles.AllowLeadingSign,CultureInfo.InvariantCulture,out n[i]) ||
                        n[i]<-1 || n[i]>9007199254740991L) {valid=false; break;}
                }
                long age=now.ToUnixTimeSeconds()-n[7];
                if(!valid || n[5]>100 || n[6]>100 || age < -120 || n[7]<1) continue;
                var sent=DateTimeOffset.FromUnixTimeSeconds(n[7]);
                if(AiMonday(sent).ToString("yyyyMMdd",CultureInfo.InvariantCulture)!=fields[0]) continue;
                item.Stamp=item.TokenStamp=n[7];
                item.Offline=String.Equals(Detail(seat,"online"),"false",StringComparison.OrdinalIgnoreCase) || Detail(seat,"status")=="Поза мережею" || Detail(seat,"status")=="Не на роботі";
                var times=Detail(seat,"ai_token_at").Split(',');
                if(times.Length==4) for(int i=0;i<4;i++) {
                    long at;
                    if(n[i+1]>=0 && (i>=2 || fields[0]==week) &&
                        long.TryParse(times[i],out at) && at>0 && at<item.TokenStamp)
                        item.TokenStamp=at;
                }
                item.HasOlder=item.TokenStamp<item.Stamp || age>180;
                item.TotalCodex=n[3]; item.TotalClaude=n[4];
                if(fields[0]!=week) continue;
                item.Codex=n[1]; item.Claude=n[2];
                bool expired=item.Offline || age>180;
                long recorded;
                item.SavedCodex=n[1]>=0 && (expired || (times.Length==4 && long.TryParse(times[0],out recorded) && recorded<n[7]));
                item.SavedClaude=n[2]>=0 && (expired || (times.Length==4 && long.TryParse(times[1],out recorded) && recorded<n[7]));
                if(!item.Offline && age<=180) { item.LimitCodex=(int)n[5]; item.LimitClaude=(int)n[6]; }
            }
            return users;
        }
        static int PositionAi(List<AiUsage> users,AiUsage user,int service,bool total=false) {
            if(user==null || user.Value(service,total)<0) return 0;
            return 1+users.Count(x=>x.Value(service,total)>user.Value(service,total));
        }
        static readonly string[] AiLabels={"Разом","Codex","Claude"};
        int aiService;
        Popup aiPopup;
        StackPanel aiBody;
        string aiDisplayKey;
        TextBlock AiText(string text,double size,Brush brush,bool bold=false) {
            var t=ComposerLabel(text,brush);
            t.FontSize=size;
            if(bold) t.FontWeight=FontWeights.SemiBold;
            return t;
        }
        Grid AiLine(params double[] widths) {
            var grid=new Grid();
            foreach(double w in widths) grid.ColumnDefinitions.Add(new ColumnDefinition {
                Width=w==0 ? GridLength.Auto : new GridLength(w,GridUnitType.Star)});
            return grid;
        }
        static void AiPut(Grid grid,int column,FrameworkElement part) {
            Grid.SetColumn(part,column); grid.Children.Add(part);
        }
        Border AiMeter(double fraction,Brush brush,double height) {
            fraction=Math.Min(1,Math.Max(0,fraction));
            var line=AiLine(Math.Max(0.0001,fraction),Math.Max(0.0001,1-fraction));
            if(fraction>0) AiPut(line,0,new Border {Background=brush,CornerRadius=new CornerRadius(height/2)});
            return new Border {Height=height,Background=Tone("#28456982",SystemColors.ControlDarkBrush),
                Child=line,CornerRadius=new CornerRadius(height/2),VerticalAlignment=VerticalAlignment.Center};
        }
        static AiUsage LatestQuota(List<AiUsage> users,int service) {
            return users.Where(u=>(service==1 ? u.LimitCodex : u.LimitClaude)>=0)
                .OrderByDescending(u=>u.Stamp).FirstOrDefault();
        }
        FrameworkElement AiQuota(List<AiUsage> users,int service) {
            var sample=LatestQuota(users,service);
            int value=sample==null ? -1 : service==1 ? sample.LimitCodex : sample.LimitClaude;
            var box=new StackPanel();
            var header=AiLine(1,0);
            AiPut(header,0,AiText(service==2 ? "Claude · тиждень" : "Codex",15,Ink,true));
            var number=AiText(value<0 ? "—" : value+"%",22,value>=0 && value<=10 ? Tone("#A33622",Ink) : Ink,true);
            ComposerId(number,"AiLimit"+service);
            AiPut(header,1,number);
            box.Children.Add(header);
            var meter=AiMeter(value/100.0,service==1 ? Tone("#167EBD",Accent) : Tone("#CD652A",Accent),7);
            meter.Margin=new Thickness(0,8,0,6);
            box.Children.Add(meter);
            box.Children.Add(AiText(sample==null ? "Немає свіжих даних" : "Оновлено о "+
                DateTimeOffset.FromUnixTimeSeconds(sample.Stamp).LocalDateTime.ToString("HH:mm"),12,Muted));
            return new Border {Child=box,CornerRadius=new CornerRadius(12),Padding=new Thickness(12,8,12,9),
                Margin=service==1 ? new Thickness(0,0,5,0) : new Thickness(5,0,0,0),
                Background=AeroTheme.Pearl,BorderBrush=opticalEdge,BorderThickness=new Thickness(1)};
        }
        FrameworkElement AiUserCard(string id,string name,bool desk=false) {
            var users=AiUsers();
            var person=users.FirstOrDefault(x=>x.Id==id);
            var body=new StackPanel {Width=330};
            body.Children.Add(AiText(name+(id==rosterSelfId && id!="" ? "  ·  Ви" : ""),16,Ink,true));
            if(desk && id!="" && id==rosterSelfId) AppendDeskDirections(body,name);
            if(person==null || person.Stamp==0) {
                var empty=AiText("Агент ще не надіслав статистику",13,Muted);
                empty.Margin=new Thickness(0,6,0,0); body.Children.Add(empty);
                return body;
            }
            var labels=AiLine(0.82,1.18,1.18);
            labels.Margin=new Thickness(0,10,0,4);
            AiPut(labels,0,AiText("Токени",12,Muted));
            foreach(int c in new[]{1,2}) {
                var title=AiText(c==1 ? "Цей тиждень" : "За весь час",12,Muted);
                title.HorizontalAlignment=HorizontalAlignment.Right;
                AiPut(labels,c,title);
            }
            body.Children.Add(labels);
            foreach(int service in new[]{1,2,0}) {
                var row=AiLine(0.82,1.18,1.18);
                row.Margin=new Thickness(0,4,0,4);
                AiPut(row,0,AiText(AiLabels[service],13,Ink,service==0));
                for(int c=1;c<=2;c++) {
                    string value=TokenCount(person.Value(service,c==2));
                    if(service==0 && person.Partial(c==2)) value+="*";
                    var text=AiText(value,13,Ink,service==0);
                    AiPut(row,c,new Viewbox {Child=text,Height=18,StretchDirection=StretchDirection.DownOnly,
                        HorizontalAlignment=HorizontalAlignment.Right});
                }
                body.Children.Add(row);
            }
            int rank=PositionAi(users,person,0), overall=PositionAi(users,person,0,true);
            var summary=AiText("Місце за тиждень: "+(rank==0 ? "—" : "№"+rank)+"   ·   Загалом: "+
                (overall==0 ? "—" : "№"+overall),13,Accent,true);
            summary.Margin=new Thickness(0,7,0,5); body.Children.Add(summary);
            body.Children.Add(AiText((person.Cached ? "Найстаріші дані " : "Дані на ")+DateTimeOffset.FromUnixTimeSeconds(person.TokenStamp).LocalDateTime.ToString("dd.MM, HH:mm")+
                (person.Partial(false)||person.Partial(true) ? "  ·  * Неповна сума" : ""),12,Muted));
            return body;
        }
        void UsageTip(FrameworkElement target,Func<FrameworkElement> card) {
            var tip=new ToolTip {Background=Tone("#F7F6FCFF",SystemColors.WindowBrush),BorderBrush=ChromeEdge,
                BorderThickness=new Thickness(1),Padding=new Thickness(14,11,14,11),FontFamily=BodyFont};
            tip.Opened+=delegate {tip.Content=card();};
            tip.Closed+=delegate {tip.Content=null;};
            target.ToolTip=tip;
            ToolTipService.SetInitialShowDelay(target,260);
            ToolTipService.SetShowDuration(target,30000);
            ToolTipService.SetShowOnDisabled(target,true);
        }
        void AttachAiStatsTip(MapDesk desk) {
            // Own and offline desks are disabled; their parent is still a tooltip target.
            UsageTip(desk.Button,()=>AiUserCard(desk.Binding==null ? "" : desk.Binding.Id,desk.Name,true));
        }

        void UpdateAiStats() {
            if(aiPopup==null || !aiPopup.IsOpen) return;
            var users=AiUsers();
            var monday=AiMonday(DateTimeOffset.UtcNow);
            var key=aiService+"|"+rosterSelfId+"|"+monday.Ticks+"|"+String.Join("|",users.Select(x=>
                x.Id+":"+x.Name+":"+x.Codex+":"+x.Claude+":"+x.TotalCodex+":"+x.TotalClaude+":"+x.LimitCodex+":"+x.LimitClaude+":"+x.Stamp/60+":"+x.TokenStamp/60+":"+x.Cached+":"+x.SavedCodex+":"+x.SavedClaude));
            if(key==aiDisplayKey) return;
            aiDisplayKey=key;
            aiBody.Children.Clear();
            var limits=AiLine(1,1);
            AiPut(limits,0,AiQuota(users,1)); AiPut(limits,1,AiQuota(users,2));
            aiBody.Children.Add(limits);
            var header=AiLine(1,0);
            header.Margin=new Thickness(0,16,0,9);
            AiPut(header,0,AiText("Рейтинг за тиждень",16,Ink,true));
            AiPut(header,1,AiText(monday.ToString("dd.MM")+" – "+monday.AddDays(6).ToString("dd.MM"),13,Muted));
            aiBody.Children.Add(header);
            var tabs=new UniformGrid {Rows=1,Columns=3,Margin=new Thickness(0,0,0,8)};
            for(int i=0;i<3;i++) {
                int service=i;
                var tab=ActionButton(AiLabels[i],delegate {
                    aiService=service; UpdateAiStats();
                    var next=(UniformGrid)aiBody.Children[2];
                    ((Button)next.Children[service]).Focus();
                });
                tab.MinHeight=32; tab.Padding=new Thickness(6,2,6,2);
                tab.Background=i==aiService ? Accent : AeroTheme.Pearl;
                tab.Foreground=i==aiService ? OnAccent : Ink;
                ComposerId(tab,"AiTab"+i);
                tabs.Children.Add(tab);
            }
            aiBody.Children.Add(tabs);
            var ordered=users.OrderByDescending(u=>u.Value(aiService)).ThenBy(u=>u.Name).ToList();
            long max=ordered.Count==0 ? 0 : ordered[0].Value(aiService);
            foreach(var user in ordered) {
                int pos=PositionAi(users,user,aiService);
                bool self=user.Id==rosterSelfId;
                long value=user.Value(aiService);
                var row=new DockPanel {LastChildFill=true};
                var rank=AiText(pos>0 ? pos.ToString() : "—",14,Muted,true);
                rank.Width=28; rank.TextAlignment=TextAlignment.Center;
                DockPanel.SetDock(rank,Dock.Left); row.Children.Add(rank);
                var total=AiText(TokenCount(value)+(aiService==0 && user.Partial(false) ? "*" : "")+
                    (user.SavedWeek(aiService) && value>=0 ? " ◷" : ""),14,Ink,true);
                total.Margin=new Thickness(10,0,4,0);
                DockPanel.SetDock(total,Dock.Right); row.Children.Add(total);
                var labels=new StackPanel {VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(6,0,6,0)};
                var name=AiText(user.Name+(self ? "  ·  Ви" : ""),14,Ink,self);
                name.TextWrapping=TextWrapping.NoWrap; name.TextTrimming=TextTrimming.CharacterEllipsis;
                labels.Children.Add(name);
                var meter=AiMeter(max>0 ? (double)value/max : 0,aiService==2 ? Tone("#C56630",Accent) :
                    aiService==1 ? Tone("#167EBD",Accent) : Tone("#11837F",Accent),4);
                meter.Margin=new Thickness(0,4,0,0);labels.Children.Add(meter);row.Children.Add(labels);
                var line=new Border {Child=row,CornerRadius=new CornerRadius(9),Padding=new Thickness(4,6,6,6),
                    Background=self ? AeroTheme.Ice : Brushes.Transparent,Margin=new Thickness(0,1,0,1)};
                UsageTip(line,()=>AiUserCard(user.Id,user.Name));
                ComposerId(line,"AiRank"+user.Id);
                aiBody.Children.Add(line);
            }
            var notes=new List<string>();
            if(max<0) notes.Add("Очікуємо статистику від агентів");
            else if(ordered.Any(u=>u.Value(aiService)<0)) notes.Add("— немає даних");
            if(aiService==0 && ordered.Any(u=>u.Partial(false))) notes.Add("* дані одного сервісу");
            if(ordered.Any(u=>u.SavedWeek(aiService) && u.Value(aiService)>=0)) notes.Add("◷ збережені дані");
            if(max>=0) notes.Insert(0,"Токени за київським часом");
            var foot=AiText(String.Join("   ·   ",notes),12,Muted);
            foot.TextWrapping=TextWrapping.Wrap; foot.Margin=new Thickness(4,9,0,0);aiBody.Children.Add(foot);
        }

        Button BuildAiStatsButton() {
            var button=ActionButton("Статистика ШІ",delegate {});
            ComposerId(button,"AiStatsButton");
            button.Padding=new Thickness(2);button.MinHeight=38;button.FontSize=13;
            button.ContentTemplate=ComposerActionFace("M3 3 V21 H22 M8 17 V11 M13 17 V5 M18 17 V8");
            button.Background=AeroTheme.Pearl;
            button.Margin=new Thickness(5,5,5,0);
            DockPanel.SetDock(button,Dock.Bottom);
            var panel=new DockPanel {Margin=new Thickness(17,12,17,15)};
            var header=new DockPanel {Margin=new Thickness(0,0,0,8)};
            var close=ComposerGlyph("Закрити статистику","M6 6 L18 18 M18 6 L6 18",delegate { aiPopup.IsOpen=false; });
            DockPanel.SetDock(close,Dock.Right); header.Children.Add(close);
            header.Children.Add(AiText("Залишок лімітів",19,Ink,true));
            DockPanel.SetDock(header,Dock.Top);panel.Children.Add(header);
            aiBody=new StackPanel();
            var scroll=new ScrollViewer {Content=aiBody,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Focusable=false};
            panel.Children.Add(scroll);
            Border frame;
            aiPopup=CreatePickerPopup(panel,button,out frame);
            aiPopup.Placement=PlacementMode.Right;
            aiPopup.HorizontalOffset=-8;
            KeyboardNavigation.SetTabNavigation(panel,KeyboardNavigationMode.Cycle);
            panel.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
                if(e.Key==Key.Escape) { aiPopup.IsOpen=false;button.Focus();e.Handled=true; }
            };
            int closedAt=unchecked(Environment.TickCount-500);
            aiPopup.Closed+=delegate {
                if(Mouse.LeftButton==MouseButtonState.Pressed && button.IsMouseOver) closedAt=Environment.TickCount;
                aiBody.Children.Clear(); aiDisplayKey=null;
            };
            button.Click+=delegate {
                if(aiPopup.IsOpen) { aiPopup.IsOpen=false;return; }
                if(unchecked((uint)(Environment.TickCount-closedAt))<300) return;
                double scale=Math.Max(1,AeroCaption.UiScale);
                panel.Width=Math.Min(470,SystemParameters.WorkArea.Width/scale-70);
                panel.MaxHeight=Math.Max(170,SystemParameters.WorkArea.Height/scale-76);
                aiPopup.IsOpen=true;
                UpdateAiStats();scroll.ScrollToHome();close.Focus();
            };
            composerWindow.IsVisibleChanged+=delegate {if(!composerWindow.IsVisible) aiPopup.IsOpen=false;};
            composerWindow.Closing+=delegate {aiPopup.IsOpen=false;};
            return button;
        }
    }
}
