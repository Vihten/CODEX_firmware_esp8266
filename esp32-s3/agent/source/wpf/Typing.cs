using System;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        TextBlock typingStatus;
        DispatcherTimer typingTimer;
        bool typingReading, typingWriting, typingActive;
        long typingNextRead, typingNextWrite;
        string typingPeer = "", typingPin = "";

        void BuildTypingStatus(Panel header) {
            typingStatus=ComposerLabel("",Accent);
            typingStatus.FontSize=12;
            typingStatus.Visibility=Visibility.Collapsed;
            ComposerId(typingStatus,"ConversationTyping");
            header.Children.Add(typingStatus);
            typingTimer=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(200)};
            typingTimer.Tick+=delegate { RefreshTypingStatus(); };
            composerWindow.Activated+=delegate {typingTimer.Start();};
            composerWindow.Deactivated+=delegate {typingTimer.Stop(); ClearTypingStatus();};
            composerWindow.Closed+=delegate {typingTimer.Stop();};
        }

        ComposerSeat CurrentTypingSeat() {
            if (!composerLoaded || composerExit || showingMap || !composerWindow.IsActive ||
                !composerWindow.IsVisible || !IsPeerId(ConversationId)) return null;
            return composerSeats.FirstOrDefault(seat=>seat.Id==ConversationId && seat.Eligible);
        }

        void ClearTypingStatus() {
            typingActive=false;
            if (typingStatus!=null) typingStatus.Visibility=Visibility.Collapsed;
        }

        async void RefreshTypingStatus() {
            var seat=CurrentTypingSeat();
            if (seat==null) {ClearTypingStatus(); return;}
            string id=seat.Id, pin=seat.Pin;
            long now=Stopwatch.GetTimestamp();
            if (typingPeer!=id || typingPin!=pin) {
                ClearTypingStatus();
                typingPeer=id; typingPin=pin; typingNextRead=0;
            }
            if (typingActive) {
                int dots=Motion.Enabled ? 1+(int)(now/(Stopwatch.Frequency/3)%3) : 3;
                typingStatus.Text="Набирає повідомлення"+new string('.',dots);
                typingStatus.Visibility=Visibility.Visible;
            }
            if (typingReading || now<typingNextRead) return;
            typingReading=true;
            typingNextRead=now+Stopwatch.Frequency*7/10;
            try {
                var result=await ComposerWork(delegate {return Call("TypingSnapshot",id,pin);});
                var current=CurrentTypingSeat();
                if (current==null || current.Id!=id || current.Pin!=pin) return;
                typingActive=ComposerFlag(result,"active");
                if (!typingActive) ClearTypingStatus();
            } catch {ClearTypingStatus();}
            finally {typingReading=false;}
        }

        async void PublishTypingPulse() {
            var seat=CurrentTypingSeat();
            long now=Stopwatch.GetTimestamp();
            if (seat==null || typingWriting || now<typingNextWrite || !composerText.IsKeyboardFocusWithin ||
                String.IsNullOrWhiteSpace(composerText.Text) || !CanEditConversation()) return;
            string id=seat.Id, pin=seat.Pin;
            typingWriting=true;
            typingNextWrite=now+2*Stopwatch.Frequency;
            try {await ComposerWork(delegate {return Call("TypingStart",id,pin);});}
            catch { }
            finally {typingWriting=false;}
        }
    }
}

