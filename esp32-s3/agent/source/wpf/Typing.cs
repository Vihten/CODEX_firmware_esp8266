using System;
using System.Diagnostics;
using System.Linq;
using System.Windows.Automation;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        DispatcherTimer typingStatus;
        long typingNextWrite;
        string typingWritePeer="", typingWritePin="";

        void InitializeTypingExpiry() {
            typingStatus=new DispatcherTimer();
            typingStatus.Tick+=delegate { RefreshTypingStatus(); };
            composerWindow.Closed+=delegate { typingStatus.Stop(); };
        }

        static string PeerCaption(ComposerSeat seat,long now) {
            return seat.TypingExpiresMs>now ? "Друкує" : seat.Status;
        }

        void RefreshTypingStatus() {
            long now=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), next=Int64.MaxValue;
            ComposerSeat current=null;
            foreach (var seat in composerSeats) {
                if (seat.Id==ConversationId) current=seat;
                if (seat.TypingExpiresMs>now) next=Math.Min(next,seat.TypingExpiresMs);
                if (seat.Caption==null) continue;
                string caption=PeerCaption(seat,now);
                seat.Caption.Text=caption;
                string count=seat.Unread.Text;
                AutomationProperties.SetName(seat.Button,seat.Name+" · "+caption+
                    (count.Length>0 ? " · Непрочитані: "+count : ""));
            }
            foreach (var desk in mapDesks) {
                var binding=desk.Binding;
                if (binding==null) continue;
                var peer=binding.Eligible && binding.Status=="У мережі" ?
                    composerSeats.FirstOrDefault(s=>s.Id==binding.Id && s.Pin==binding.Pin) : null;
                desk.Detail.Text=peer!=null && peer.TypingExpiresMs>now ? "Друкує" : binding.Status;
                AutomationProperties.SetName(desk.Button,desk.Name+" · "+desk.Detail.Text);
            }
            if (headerStatus!=null)
                headerStatus.Text=ConversationId=="all" ? "Групова розмова" : current==null ? "" : PeerCaption(current,now);
            if (typingStatus==null) return;
            typingStatus.Stop();
            if (next!=Int64.MaxValue) {
                typingStatus.Interval=TimeSpan.FromMilliseconds(Math.Min(next-now,6000));
                typingStatus.Start();
            }
        }

        ComposerSeat CurrentTypingSeat() {
            if (!composerLoaded || composerExit || !composerWindow.IsActive || !composerWindow.IsVisible) return null;
            if (showingMap) {
                if (composerSelection.Count!=1 || ConversationId=="all") return null;
                var selected=composerSelection.First();
                string slot;
                if (!IsPeerId(selected.Key)) return null;
                pinnedDesks.TryGetValue(selected.Key,out slot);
                var desk=mapDesks.FirstOrDefault(d=>(slot==null || d.Name==slot) && d.Binding!=null &&
                    d.Binding.Id==selected.Key && d.Binding.Pin==selected.Value && MapAvailable(d));
                return desk==null ? null : desk.Binding;
            }
            string pin;
            if (!IsPeerId(ConversationId) || !composerSelection.TryGetValue(ConversationId,out pin)) return null;
            return composerSeats.FirstOrDefault(s=>s.Id==ConversationId && s.Pin==pin && CanSelectSeat(s));
        }

        async void PublishTypingPulse() {
            var seat=CurrentTypingSeat();
            long now=Stopwatch.GetTimestamp();
            // «Друкує» next to a name, followed by an anonymous message, would give the author away.
            if (seat==null || composeAnonymous ||
                (typingWritePeer==seat.Id && typingWritePin==seat.Pin && now<typingNextWrite) || !composerText.IsKeyboardFocusWithin ||
                String.IsNullOrWhiteSpace(composerText.Text) || !CanEditConversation()) return;
            string id=seat.Id, pin=seat.Pin;
            typingWritePeer=id; typingWritePin=pin;
            typingNextWrite=now+2*Stopwatch.Frequency;
            try {
                await ComposerWork(delegate {
                    if (Stopwatch.GetTimestamp()-now<2*Stopwatch.Frequency) Call("TypingStart",id,pin);
                    return true;
                });
            }
            catch { }
        }
    }
}

