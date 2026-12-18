using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        const string PinShape="M8,3 L16,3 M9,3 L9,10 L5,15 L19,15 L15,10 L15,3 M12,15 L12,22";
        Dictionary<string,List<string>> pins;
        DockPanel pinnedStrip;
        string currentPin, pinPeer;
        TextBlock pinTitle, pinSnippet;
        Button nextPin;
        string PinPath { get { return Path.Combine(Root,"message-pins.json"); } }

        List<string> PinsFor(string peer) {
            if (pins==null) {
                pins=new Dictionary<string,List<string>>();
                try {
                    var file=new FileInfo(PinPath);
                    if (file.Exists && file.Length<1048576) {
                        var data=new JavaScriptSerializer().Deserialize<Dictionary<string,List<string>>>(File.ReadAllText(PinPath));
                        if(data!=null) foreach(var pair in data)
                            if(pair.Value!=null) pins[pair.Key]=pair.Value.Where(x=>!String.IsNullOrEmpty(x)).Distinct().ToList();
                    }
                } catch(Exception) { threadError.Text="Не вдалося прочитати закріплення."; }
            }
            List<string> result;
            return pins.TryGetValue(peer??"",out result) ? result : new List<string>();
        }

        void TogglePin(ThreadMessage message) {
            if (!CanQuote(message) || String.IsNullOrEmpty(threadPeer) || threadPeer!=message.Thread) return;
            string id=message.Entry.Id;
            var list=new List<string>(PinsFor(threadPeer));
            bool removed=list.Remove(id);
            if(!removed) list.Insert(0,id);
            var updated=new Dictionary<string,List<string>>(pins);
            if(list.Count==0) updated.Remove(threadPeer); else updated[threadPeer]=list;
            try {
                string json=new JavaScriptSerializer().Serialize(updated);
                if(System.Text.Encoding.UTF8.GetByteCount(json)>=1048576) throw new IOException();
                WriteBoardSetting(PinPath,json);
            } catch(Exception) { threadError.Text="Не вдалося зберегти закріплення."; return; }
            pins=updated;
            currentPin=removed ? null : id;
            UpdatePins(threadHistory);
        }

        Button PinTool(string title,string glyph,string id,Action click) {
            var button=JournalId(ActionButton(title,delegate { click(); }),id);
            JournalActionFace(button);
            button.ToolTip=title;
            button.MinWidth=button.MinHeight=0;
            button.Width=button.Height=36;
            button.Padding=new Thickness(9);
            button.Content=JournalGlyph(button,glyph);
            System.Windows.Automation.AutomationProperties.SetName(button,title);
            return button;
        }

        void AddPinAction(StackPanel row,ThreadMessage message,System.Windows.Controls.Primitives.Popup popup) {
            bool pinned=PinsFor(message.Thread).Contains(message.Entry.Id);
            row.Children.Add(PinTool(pinned ? "Відкріпити" : "Закріпити для себе",
                pinned ? PinShape+" M3,3 L21,21" : PinShape,"TogglePin",delegate {
                    popup.IsOpen=false;
                    TogglePin(message);
                }));
        }

        List<string> activePins=new List<string>();
        void BuildPins() {
            pinnedStrip=JournalId(new DockPanel {Visibility=Visibility.Collapsed,Margin=new Thickness(2,1,2,1),
                Background=Brushes.Transparent},"PinnedStrip");
            var shell=new Border {Child=pinnedStrip,Background=AeroTheme.Pearl,CornerRadius=new CornerRadius(11),Margin=new Thickness(7,0,7,4)};
            shell.SetBinding(UIElement.VisibilityProperty,new System.Windows.Data.Binding("Visibility"){Source=pinnedStrip});
            DockPanel.SetDock(shell,Dock.Top);
            threadPane.Children.Add(shell);
            var remove=PinTool("Відкріпити",MaterialIcons.Close,"UnpinMessage",delegate {
                var m=threadHistory.FirstOrDefault(x=>x.Entry.Id==currentPin);
                if(m!=null) TogglePin(m);
            });
            DockPanel.SetDock(remove,Dock.Right); pinnedStrip.Children.Add(remove);
            nextPin=PinTool("Наступне закріплення","M5,9 L12,16 L19,9","NextPin",delegate {
                if(activePins.Count==0) return;
                currentPin=activePins[(activePins.IndexOf(currentPin)+1)%activePins.Count];
                UpdatePins(threadHistory);
            });
            DockPanel.SetDock(nextPin,Dock.Right); pinnedStrip.Children.Add(nextPin);
            var jump=JournalId(ActionButton("Перейти до повідомлення",delegate { JumpPin(); }),"JumpPin");
            JournalActionFace(jump);
            jump.HorizontalContentAlignment=HorizontalAlignment.Stretch;
            jump.Padding=new Thickness(8,2,4,2);
            var line=new DockPanel();
            var icon=JournalGlyph(jump,PinShape); icon.Width=icon.Height=17; icon.Margin=new Thickness(0,0,9,0);
            line.Children.Add(icon);
            var labels=new StackPanel();
            pinTitle=new TextBlock {FontSize=12,FontWeight=FontWeights.SemiBold,Foreground=Ink,TextTrimming=TextTrimming.CharacterEllipsis};
            pinSnippet=new TextBlock {FontSize=13,Foreground=Muted,TextTrimming=TextTrimming.CharacterEllipsis};
            labels.Children.Add(pinTitle); labels.Children.Add(pinSnippet); line.Children.Add(labels);
            jump.Content=line;
            pinnedStrip.Children.Add(jump);
        }

        void UpdatePins(List<ThreadMessage> history) {
            if(pinPeer!=threadPeer) {pinPeer=threadPeer;currentPin=null;}
            var saved=PinsFor(threadPeer);
            if(saved.Count==0) { pinnedStrip.Visibility=Visibility.Collapsed; activePins.Clear(); return; }
            var available=new HashSet<string>(history.Select(m=>m.Entry.Id));
            activePins=saved.Where(available.Contains).ToList();
            if(activePins.Count==0) { pinnedStrip.Visibility=Visibility.Collapsed;return; }
            if(!activePins.Contains(currentPin)) currentPin=activePins[0];
            var entry=history.First(m=>m.Entry.Id==currentPin).Entry;
            pinTitle.Text="Закріплено"+(activePins.Count>1 ? "  ·  "+(activePins.IndexOf(currentPin)+1)+" / "+activePins.Count : "");
            pinSnippet.Text=QuoteSnippet(entry);
            nextPin.Visibility=activePins.Count>1 ? Visibility.Visible : Visibility.Collapsed;
            pinnedStrip.Visibility=Visibility.Visible;
        }

        void JumpPin() {
            int index=threadHistory.FindIndex(m=>m.Entry.Id==currentPin);
            if(index<0) return;
            if(!threadCards.ContainsKey(currentPin)) {
                PaintThread(false,jumpIndex:index);
            }
            ThreadCard card;
            if(threadCards.TryGetValue(currentPin,out card)) {
                threadScroll.UpdateLayout();
                RevealQuoted(MessageKey((ThreadMessage)card.Tag));
            }
        }

        DispatcherTimer previewDelay;
        Border draftPreview;
        void BuildDraftPreview() {
            if(previewDelay!=null) previewDelay.Stop();
            draftPreview=JournalId(new Border {Visibility=Visibility.Collapsed,Margin=new Thickness(5,0,5,0)},"DraftLinkPreview");
            composerEditor.Children.Insert(0,draftPreview);
            previewDelay=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(240)};
            previewDelay.Tick+=delegate {
                previewDelay.Stop();
                draftPreview.Tag=PreviewUri(composerText.Text);
                draftPreview.Child=LinkCard(composerText.Text);
                draftPreview.Visibility=draftPreview.Child==null ? Visibility.Collapsed : Visibility.Visible;
            };
            composerText.TextChanged+=delegate {
                previewDelay.Stop();
                if(draftPreview.Child!=null && (Uri)draftPreview.Tag==PreviewUri(composerText.Text)) return;
                draftPreview.Visibility=Visibility.Collapsed;
                draftPreview.Child=null;
                if(composerText.Text.Length>=7) previewDelay.Start();
            };
        }
    }
}
