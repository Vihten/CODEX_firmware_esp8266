using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace OfficeChat {
    partial class ChatApp {
        // Replies and forwards travel inside the text, like flags and tapbacks: an invisible mark, then one
        // readable line, so an older client still shows "» Name: snippet" or "↪ Переслано від Name" above the text.
        //   ⁣⟦q:<message uuid>⟧⁣» Name: snippet\n<text>
        //   ⁣⟦f⟧⁣↪ Переслано від Name\n<text>
        // The whole message stays within the 512-byte limit, so the readable line is kept short.
        const string ForwardIntro="↪ Переслано від ";
        static readonly Regex ContextMark=new Regex(
            "^(?:⁣⟦q:([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})⟧⁣» ([^\r\n]{1,160})|⁣⟦f⟧⁣↪ Переслано від ([^\r\n]{1,80}))(?:\r?\n|$)");

        static string StripContext(string text,out string quoteId,out string quoteLine,out string forwardFrom) {
            quoteId=quoteLine=forwardFrom="";
            var m=ContextMark.Match(text ?? "");
            if (!m.Success) return text;
            if (m.Groups[1].Success) { quoteId=m.Groups[1].Value.ToLowerInvariant(); quoteLine=m.Groups[2].Value; }
            else forwardFrom=m.Groups[3].Value;
            return text.Substring(m.Length);
        }

        // Cut by text elements so an emoji or a combined letter is never split.
        static string ShortLine(string text,int limit) {
            text=Regex.Replace(text ?? "","[\\x00-\\x1f\\x7f]+"," ").Trim();
            var info=new StringInfo(text);
            return info.LengthInTextElements<=limit ? text : info.SubstringByTextElements(0,limit-1).TrimEnd()+"…";
        }

        static string QuoteSnippet(JournalEntry entry) {
            string text=(entry.Text ?? "").Replace("\r\n","\n").Trim();
            int line=text.IndexOf('\n');
            if (line>=0) text=text.Substring(0,line).TrimEnd()+" …";
            if (text.Length==0) {
                if (entry.Items.Length>0) text=(HistoryRaster(entry.Items[0]) ? "🖼 " : "📎 ")+entry.Items[0].Name;
                else if (entry.File.Length>0) text="📎 "+entry.File;
                else text="Повідомлення";
            }
            return ShortLine(text,40);
        }

        string AuthorOf(ThreadMessage message) {
            if (message.Outgoing) return selfName.Length>0 ? selfName : "Колега";
            return message.Entry.Sender.Length>0 ? message.Entry.Sender : "Колега";
        }

        static bool CanQuote(ThreadMessage message) {
            if (message==null || message.Progress!=null) return false;
            string id=message.Entry.Id;
            if (message.Outgoing && id.StartsWith("sent-",StringComparison.Ordinal)) id=id.Substring(5);
            Guid parsed;
            return Guid.TryParseExact(id,"D",out parsed);
        }

        // ---- The strip above the composer field: "Відповідь Марті" / "Пересилання", with a close key ----

        string composerContextMark="";
        Border composerContextStrip;
        TextBlock composerContextTitle, composerContextLine;

        string ContextPrefix() {
            // The LED board shows raw text, so it never receives a reply or forward header.
            return composerSelection.ContainsKey("board") ? "" : composerContextMark;
        }

        FrameworkElement BuildComposerContextStrip() {
            composerContextTitle=JournalId(new TextBlock {FontWeight=FontWeights.SemiBold,FontSize=12.5,Foreground=Accent,
                TextTrimming=TextTrimming.CharacterEllipsis},"ComposerContextTitle");
            composerContextLine=JournalId(new TextBlock {FontSize=12.5,Foreground=Muted,TextTrimming=TextTrimming.CharacterEllipsis},"ComposerContextLine");
            var text=new StackPanel {VerticalAlignment=VerticalAlignment.Center};
            text.Children.Add(composerContextTitle); text.Children.Add(composerContextLine);
            var close=JournalId(ActionButton("Скасувати",delegate {SetComposerContext("","","",true);}),"ComposerContextClose");
            JournalActionFace(close);
            close.Width=close.Height=close.MinHeight=26; close.Padding=new Thickness(0); close.ToolTip="Скасувати";
            var glyph=JournalGlyph(close,MaterialIcons.Close); glyph.Width=glyph.Height=11; close.Content=glyph;
            close.VerticalAlignment=VerticalAlignment.Center;
            var bar=new Border {Width=3,CornerRadius=new CornerRadius(1.5),Background=Accent,Margin=new Thickness(0,1,8,1)};
            var row=new DockPanel();
            DockPanel.SetDock(bar,Dock.Left); row.Children.Add(bar);
            DockPanel.SetDock(close,Dock.Right); row.Children.Add(close);
            row.Children.Add(text);
            composerContextStrip=JournalId(new Border {Child=row,Padding=new Thickness(2,2,2,4),Margin=new Thickness(0,2,0,2),
                Visibility=Visibility.Collapsed},"ComposerContext");
            return composerContextStrip;
        }

        // `edited` marks a change made by the user, so the draft is saved; restoring a saved draft passes false.
        void SetComposerContext(string mark,string title,string line,bool edited) {
            composerContextMark=mark ?? "";
            if (composerContextStrip==null) return;
            bool show=composerContextMark.Length>0;
            composerContextTitle.Text=title ?? ""; composerContextLine.Text=line ?? "";
            composerContextLine.Visibility=String.IsNullOrEmpty(line) ? Visibility.Collapsed : Visibility.Visible;
            AutomationProperties.SetName(composerContextStrip,show ? title+" · "+line : "");
            if (show && composerContextStrip.Visibility!=Visibility.Visible) {
                composerContextStrip.Visibility=Visibility.Visible;
                Motion.Appear(composerContextStrip,1,0,6,new Point(0.5,1),Motion.Standard,false,true);
            } else if (!show) composerContextStrip.Visibility=Visibility.Collapsed;
            if (edited) { ComposerEdited(); UpdateComposerControls(); }
        }

        // A saved draft brings its header back into the strip.
        void RestoreComposerContext(string quoteId,string quoteLine,string forwardFrom) {
            if (quoteId.Length>0) SetComposerContext(QuoteMark(quoteId,quoteLine),"Відповідь",quoteLine,false);
            else if (forwardFrom.Length>0) SetComposerContext(ForwardMark(forwardFrom),"Пересилання",ForwardIntro+forwardFrom,false);
            else SetComposerContext("","","",false);
        }

        static string QuoteMark(string id,string line) { return "⁣⟦q:"+id+"⟧⁣» "+line+"\n"; }
        static string ForwardMark(string author) { return "⁣⟦f⟧⁣"+ForwardIntro+author+"\n"; }

        void StartReply(ThreadMessage message) {
            if (!CanQuote(message) || composerText==null) return;
            string who=ShortLine(AuthorOf(message),24);
            string line=who+": "+QuoteSnippet(message.Entry);
            SetComposerContext(QuoteMark(MessageKey(message),line),message.Outgoing ? "Відповідь на ваше повідомлення" : "Відповідь · "+who,
                QuoteSnippet(message.Entry),true);
            composerText.Focus(); Keyboard.Focus(composerText);
            composerText.CaretIndex=composerText.Text.Length;
        }

        // Forwarding opens the chosen conversation with the text and files already in the draft;
        // the user can add a word and sends it as any other message.
        void ForwardTo(ThreadMessage message,string conversation) {
            var entry=message.Entry;
            var paths=new List<string>();
            string missing=null;
            foreach (var item in entry.Items.Where(i=>i.Actionable)) {
                try { paths.Add(JournalFilePath(entry.Id,item)); }
                catch (Exception ex) { missing=ex.GetBaseException().Message; }
            }
            SelectConversation(conversation);
            if (ConversationId!=conversation || !CanEditConversation()) {
                composerStatus.Text="Не вдалося відкрити розмову для пересилання.";
                return;
            }
            string text=(entry.Text ?? "").Replace("\r\n","\n").Replace("\n",Environment.NewLine);
            if (text.Length>0) {
                string current=composerText.Text;
                composerText.Text=current.Trim().Length==0 ? text : current.TrimEnd()+Environment.NewLine+text;
            }
            SetComposerContext(ForwardMark(ShortLine(AuthorOf(message),24)),"Пересилання",ForwardIntro+ShortLine(AuthorOf(message),24),true);
            if (paths.Count>0) ChooseComposerSources(paths.ToArray());
            if (missing!=null) composerStatus.Text="Частину вкладень не знайдено: "+missing;
            composerText.Focus(); Keyboard.Focus(composerText);
            composerText.CaretIndex=composerText.Text.Length;
        }

        // ---- In the bubble: a quote block above the text, or a quiet "forwarded from" line ----

        void AddMessageContext(StackPanel stack,ThreadMessage message) {
            var entry=message.Entry;
            var ink=ThreadInk(message.Outgoing);
            if (entry.ForwardFrom.Length>0) {
                var from=JournalId(JournalLabel(ForwardIntro+entry.ForwardFrom,ThreadMeta(message.Outgoing)),"MessageForwarded");
                from.FontSize=12; from.FontStyle=FontStyles.Italic; from.Margin=new Thickness(0,2,0,0);
                stack.Children.Add(from);
            }
            if (entry.QuoteId.Length==0) return;
            string who=entry.QuoteLine, snippet="";
            int colon=entry.QuoteLine.IndexOf(": ",StringComparison.Ordinal);
            if (colon>0) { who=entry.QuoteLine.Substring(0,colon); snippet=entry.QuoteLine.Substring(colon+2); }
            var quoted=threadMessages.FirstOrDefault(m=>CanQuote(m) && MessageKey(m)==entry.QuoteId);
            if (quoted!=null && quoted.Outgoing) who="Ви";
            var name=new TextBlock {Text=who,FontWeight=FontWeights.SemiBold,FontSize=12.5,Foreground=message.Outgoing ? ink : Accent,
                TextTrimming=TextTrimming.CharacterEllipsis};
            var line=new TextBlock {Text=snippet,FontSize=12.5,Foreground=ink,Opacity=0.82,TextTrimming=TextTrimming.CharacterEllipsis};
            var text=new StackPanel(); text.Children.Add(name); if (snippet.Length>0) text.Children.Add(line);
            var bar=new Border {Width=3,CornerRadius=new CornerRadius(1.5),Background=message.Outgoing ? ink : Accent,Margin=new Thickness(0,0,7,0)};
            var row=new DockPanel(); DockPanel.SetDock(bar,Dock.Left); row.Children.Add(bar); row.Children.Add(text);
            var block=JournalId(new Border {Child=row,Padding=new Thickness(6,4,8,5),Margin=new Thickness(0,4,0,2),CornerRadius=new CornerRadius(8),
                Background=SystemParameters.HighContrast ? Brushes.Transparent :
                    (Brush)new SolidColorBrush(message.Outgoing ? Color.FromArgb(46,255,255,255) : Color.FromArgb(40,0x1E,0x88,0xD8)),
                Cursor=Cursors.Hand,ToolTip="Показати повідомлення"},"MessageQuote");
            AutomationProperties.SetName(block,"Цитата · "+entry.QuoteLine);
            string target=entry.QuoteId;
            block.MouseLeftButtonUp+=delegate(object sender,MouseButtonEventArgs e) { e.Handled=true; RevealQuoted(target); };
            stack.Children.Add(block);
        }

        void RevealQuoted(string key) {
            var card=threadCards.Values.FirstOrDefault(c=>CanQuote(c.Tag as ThreadMessage) && MessageKey((ThreadMessage)c.Tag)==key);
            if (card==null) { threadError.Text="Повідомлення, на яке відповіли, вже не в цій історії."; return; }
            card.BringIntoView();
            if (!Motion.Enabled) return;
            var pulse=new DoubleAnimation(0.45,1,TimeSpan.FromMilliseconds(520)) {EasingFunction=new SineEase {EasingMode=EasingMode.EaseOut}};
            card.BeginAnimation(UIElement.OpacityProperty,pulse);
        }

        // ---- Actions in the bar that opens on right-click or double-click ----

        void AddMessageActions(StackPanel row,ThreadMessage message,Popup popup) {
            if (!CanQuote(message)) return;
            if (row.Children.Count>0)
                row.Children.Add(new Border {Width=1,Margin=new Thickness(5,6,5,6),Background=new SolidColorBrush(Color.FromArgb(90,0x1E,0x5A,0x96))});
            Func<string,string,string,Action,Button> key=delegate(string label,string glyph,string id,Action act) {
                var button=JournalId(ActionButton(label,delegate {popup.IsOpen=false; act();}),id);
                JournalActionFace(button);
                button.Height=40; button.MinHeight=40; button.Padding=new Thickness(10,0,12,0); button.Margin=new Thickness(2,0,2,0);
                var face=new StackPanel {Orientation=Orientation.Horizontal};
                var path=JournalGlyph(button,glyph); path.Width=path.Height=17; path.Margin=new Thickness(0,0,6,0);
                face.Children.Add(path);
                face.Children.Add(new TextBlock {Text=label,VerticalAlignment=VerticalAlignment.Center,FontSize=13});
                button.Content=face;
                return button;
            };
            // Nothing is written from the anonymous list, so its messages can be forwarded but not answered in place.
            if (message.Thread!=AnonThread) row.Children.Add(key("Відповісти",MaterialIcons.Reply,"MessageReply",delegate {StartReply(message);}));
            Button forward=null;
            forward=key("Переслати",MaterialIcons.Forward,"MessageForward",delegate {ShowForwardTargets(forward.IsLoaded ? (UIElement)forward : threadPane,message);});
            row.Children.Add(forward);
        }

        // Whom to forward to: the group and every colleague who can receive a message now.
        void ShowForwardTargets(UIElement anchor,ThreadMessage message) {
            var list=new StackPanel {MinWidth=220};
            list.Children.Add(new TextBlock {Text="Переслати…",FontWeight=FontWeights.SemiBold,Foreground=Ink,Margin=new Thickness(10,4,10,6)});
            var frame=new Border {Child=list,Padding=new Thickness(6),CornerRadius=new CornerRadius(16),BorderThickness=new Thickness(1),Margin=new Thickness(10),
                BorderBrush=new SolidColorBrush(Color.FromArgb(230,255,255,255)),
                Background=SystemParameters.HighContrast ? SystemColors.WindowBrush : (Brush)new LinearGradientBrush(Color.FromArgb(248,255,255,255),Color.FromArgb(240,0xD8,0xEC,0xFB),90),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=18,ShadowDepth=3,Opacity=0.28,Color=Color.FromRgb(0x1A,0x4A,0x7A)}};
            var popup=new Popup {Child=frame,PlacementTarget=threadPane,Placement=PlacementMode.Center,AllowsTransparency=true,StaysOpen=false,
                PopupAnimation=PopupAnimation.None};
            JournalId(frame,"ForwardTargets");
            Action<string,string> add=delegate(string id,string name) {
                var choice=JournalId(ActionButton(name,delegate {popup.IsOpen=false; ForwardTo(message,id);}),"ForwardTo"+id);
                JournalActionFace(choice);
                choice.HorizontalContentAlignment=HorizontalAlignment.Left; choice.Padding=new Thickness(10,6,10,6); choice.Margin=new Thickness(0,1,0,1);
                choice.Content=new TextBlock {Text=name,TextTrimming=TextTrimming.CharacterEllipsis};
                list.Children.Add(choice);
            };
            add("all","Усі");
            foreach (var seat in composerSeats.Where(s=>s.Id!="board" && s.Id!=rosterSelfId && s.Eligible && IsPeerId(s.Id)).OrderBy(s=>s.Name,StringComparer.CurrentCulture))
                add(seat.Id,seat.Name);
            if (list.Children.Count==2 && composerSeats.All(s=>!s.Eligible || s.Id=="board"))
                list.Children.Add(new TextBlock {Text="Колеги зараз недоступні",Foreground=Muted,Margin=new Thickness(10,4,10,4)});
            forwardPopup=popup;
            popup.IsOpen=true;
            if (Motion.Enabled) Motion.Appear(frame,0.9,0,8,new Point(0.5,0.5),Motion.Standard,true,true);
        }

        Popup forwardPopup;
    }
}
