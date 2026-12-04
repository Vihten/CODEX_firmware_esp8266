using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;

namespace OfficeChat {
    partial class ChatApp {
        sealed class MapDesk {
            public string Name;
            public ToggleButton Button;
            public TextBlock Label, Detail;
            public ComposerSeat Binding;
        }

        readonly List<MapDesk> mapDesks=new List<MapDesk>();
        readonly Dictionary<string,string> pinnedDesks=new Dictionary<string,string>(StringComparer.Ordinal);
        bool showingMap, mapExpanded, mapSubset;
        StackPanel mapGroups;
        ScrollViewer officeMap;
        Button mapWrite, mapPeers, mapEveryone;

        void AddMapDesk(Grid grid,string name,int col,int row,int width,int height) {
            bool board=name=="Табло";
            var button=new ToggleButton {Margin=new Thickness(4),Background=AeroTheme.Pearl,
                BorderBrush=opticalEdge,BorderThickness=new Thickness(0,1,0,0),
                Padding=new Thickness(9,4,3,4),Template=ComposerTemplate(typeof(ToggleButton),board ? 10 : 16,true,false)};
            if (board) {button.MaxWidth=150; button.Height=38;}
            var alignment=board ? HorizontalAlignment.Center : HorizontalAlignment.Left;
            var face=new StackPanel {HorizontalAlignment=alignment};
            var title=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=alignment};
            var mark=ComposerIcon(MaterialIcons.Check,11);
            mark.Stroke=Ink;
            mark.Margin=new Thickness(0,0,4,0);
            mark.VerticalAlignment=VerticalAlignment.Center;
            mark.SetBinding(UIElement.VisibilityProperty,new System.Windows.Data.Binding("IsChecked") {
                Source=button,Converter=new BooleanToVisibilityConverter()});
            title.Children.Add(mark);
            var label=ComposerLabel(name,Ink);
            label.FontWeight=FontWeights.SemiBold;
            title.Children.Add(label);
            face.Children.Add(title);
            var detail=ComposerLabel("Поза мережею",Muted);
            detail.FontSize=12;
            detail.TextAlignment=TextAlignment.Left;
            detail.Margin=new Thickness(0,2,0,0);
            if (!board) face.Children.Add(detail);
            button.Content=face;
            var desk=new MapDesk {Name=name,Button=button,Label=label,Detail=detail};
            mapDesks.Add(desk);
            Grid.SetColumn(button,col); Grid.SetRow(button,row);
            Grid.SetColumnSpan(button,width); Grid.SetRowSpan(button,height);
            grid.Children.Add(button);
            RoutedEventHandler changed=delegate {
                if (composerSyncingSelection || !showingMap || !MapAvailable(desk)) return;
                if (button.IsChecked==true) PinDesk(desk);
                else {composerSelection.Remove(desk.Binding.Id); pinnedDesks.Remove(desk.Binding.Id);}
                MapSelectionChanged(false);
            };
            button.Checked+=changed;
            button.Unchecked+=changed;
        }

        void BuildOfficeMap(DockPanel footer) {
            var mapPage=new StackPanel {Margin=new Thickness(8,10,8,8)};
            officeMap=new ScrollViewer {Content=mapPage,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
            ComposerId(officeMap,"OfficeMap");
            var header=new DockPanel {MinHeight=46,Margin=new Thickness(3,0,0,4)};
            mapPage.Children.Add(header);
            var heading=ComposerLabel("Оберіть отримувачів",Ink);
            heading.FontSize=22;
            heading.FontWeight=FontWeights.SemiBold;
            header.Children.Add(heading);
            var grid=new Grid();
            for (int i=0;i<7;i++) grid.ColumnDefinitions.Add(new ColumnDefinition {
                Width=i==2 || i==5 ? new GridLength(20) : new GridLength(1,GridUnitType.Star)});
            grid.RowDefinitions.Add(new RowDefinition());
            grid.RowDefinitions.Add(new RowDefinition());
            AddMapDesk(grid,"Табло",0,0,2,1);
            AddMapDesk(grid,"Влад",0,1,1,1);
            AddMapDesk(grid,"Олексій",1,1,1,1);
            AddMapDesk(grid,"Нестор",3,0,1,1);
            AddMapDesk(grid,"Дімасік",4,0,1,1);
            AddMapDesk(grid,"Саша",3,1,1,1);
            AddMapDesk(grid,"Микола",4,1,1,1);
            AddMapDesk(grid,"Олег",6,0,1,2);
            var mapScroll=new ScrollViewer {HorizontalScrollBarVisibility=ScrollBarVisibility.Auto,
                VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
            var deskFrame=new Border {Child=grid,Padding=new Thickness(4),Height=166,MinWidth=540,
                CornerRadius=new CornerRadius(20),Background=Brushes.Transparent,BorderBrush=opticalEdge,BorderThickness=new Thickness(0,1,0,0)};
            deskFrame.SetBinding(FrameworkElement.WidthProperty,new System.Windows.Data.Binding("ActualWidth") {Source=mapScroll});
            mapScroll.Content=deskFrame;
            mapPage.Children.Add(mapScroll);
            mapGroups=new StackPanel {Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
            mapGroups.Margin=new Thickness(0,6,0,0);
            mapPage.Children.Add(mapGroups);
            mapPeers=ActionButton("Усім",delegate {SelectMappedGroup(false);});
            mapEveryone=ActionButton("Усім і на табло",delegate {SelectMappedGroup(true);});
            ComposerId(mapPeers,"MapAllPeers");
            ComposerId(mapEveryone,"MapAllWithBoard");
            foreach (var chip in new[] {mapPeers,mapEveryone}) {
                chip.Template=ComposerTemplate(typeof(Button),10,false,false);
                chip.Width=chip==mapPeers ? 76 : 134;
                chip.Height=36;
                chip.Padding=new Thickness(6,3,6,3);
                chip.Foreground=SystemParameters.HighContrast ? Ink : Accent;
                chip.Background=AeroTheme.Pearl;
                chip.BorderBrush=opticalEdge;
                chip.BorderThickness=new Thickness(0,1,0,0);
                chip.Margin=new Thickness(2,0,6,0);
                mapGroups.Children.Add(chip);
            }
            mapWrite=ActionButton("Написати",delegate {ExpandMapEditor();});
            mapWrite.Template=ComposerTemplate(typeof(Button),13,false,true);
            mapWrite.ContentTemplate=ComposerActionFace(MaterialIcons.Chat);
            mapWrite.Background=AeroTheme.Lagoon;
            mapWrite.Foreground=OnAccent;
            mapWrite.Width=132; mapWrite.Height=46;
            mapWrite.BorderThickness=new Thickness(0);
            ComposerId(mapWrite,"WriteMessage");
            DockPanel.SetDock(mapWrite,Dock.Right);
            footer.Children.Insert(0,mapWrite);
        }

        bool MapAvailable(MapDesk desk) {
            return desk.Binding!=null && CanSelectSeat(desk.Binding);
        }

        void ApplyMapRoster(Dictionary<string,object> roster) {
            var rows=DetailRows(roster,"map_seats").ToList();
            foreach (var desk in mapDesks) {
                var row=rows.FirstOrDefault(r=>Detail(r,"name")==desk.Name);
                string id=Detail(row,"id"),pin=Detail(row,"fingerprint");
                desk.Binding=new ComposerSeat {Id=id,Pin=pin,Name=desk.Name,
                    Eligible=ComposerFlag(row,"enabled") && ValidComposerIdentity(id,pin)};
                string status=Detail(row,"status");
                bool self=id.Length>0 && id==Detail(roster,"self_id");
                if (self) desk.Binding.Eligible=false;
                desk.Detail.Text=self ? "Ваш стіл" : status.Length>0 ? status : "Поза мережею";
                desk.Button.Tag=self ? "OwnDesk" : null;
                desk.Button.BorderBrush=self ? Accent : opticalEdge;
                desk.Button.BorderThickness=self ? new Thickness(2,0,0,0) : new Thickness(0,1,0,0);
                AutomationProperties.SetName(desk.Button,desk.Name+" · "+desk.Detail.Text);
                ComposerId(desk.Button,id.Length>0 ? "MapSeat"+id : "MapDesk"+desk.Name);
            }
        }

        void PinDesk(MapDesk desk) {
            composerSelection[desk.Binding.Id]=desk.Binding.Pin;
            if (desk.Binding.Id!="board") pinnedDesks[desk.Binding.Id]=desk.Name;
        }

        void SelectMappedGroup(bool withBoard) {
            composerSelection.Clear();
            pinnedDesks.Clear();
            foreach (var desk in mapDesks) {
                if (MapAvailable(desk) && (withBoard || desk.Binding.Id!="board")) PinDesk(desk);
            }
            MapSelectionChanged(true);
        }

        void MapSelectionChanged(bool everyone) {
            var peers=composerSelection.Keys.Where(id=>id!="board").ToArray();
            mapSubset=!everyone && peers.Length>1;
            draftConversation=everyone && peers.Length>0 ? "all" : peers.Length==1 ? peers[0] : "";
            ConversationId=draftConversation;
            ComposerEdited();
            ExpandMapEditor();
        }

        void ExpandMapEditor() {
            mapExpanded=true;
            UpdateComposerControls();
            composerText.Focus();
        }

        void UpdateMapControls() {
            if (officeMap==null) return;
            int selected=0, mappedPins=0;
            bool anyPeer=false,anyDesk=false;
            foreach (var desk in mapDesks) {
                bool available=MapAvailable(desk);
                desk.Button.IsEnabled=available;
                desk.Label.Foreground=available ? Ink : Muted;
                desk.Detail.Foreground=SystemParameters.HighContrast && !available ? SystemColors.GrayTextBrush : Muted;
                anyDesk|=available;
                anyPeer|=available && desk.Binding.Id!="board";
                string pin,slot;
                bool chosen=desk.Binding!=null && composerSelection.TryGetValue(desk.Binding.Id,out pin) &&
                    pin==desk.Binding.Pin && (!pinnedDesks.TryGetValue(desk.Binding.Id,out slot) || slot==desk.Name);
                SetComposerChecked(desk.Button,chosen);
                if (chosen && available) {
                    selected++;
                    if (pinnedDesks.ContainsKey(desk.Binding.Id)) mappedPins++;
                }
            }
            mapGroups.Visibility=showingMap ? Visibility.Visible : Visibility.Collapsed;
            mapWrite.Visibility=showingMap && !mapExpanded ? Visibility.Visible : Visibility.Collapsed;
            if (!showingMap) {
                if (mappedPins!=composerSelection.Keys.Count(pinnedDesks.ContainsKey)) {
                    composerSend.IsEnabled=false;
                    if (CanEditConversation()) {
                        composerBindingHint.Text="Прив’язка робочого місця змінилася. Перевірте схему.";
                        composerBindingHint.Visibility=Visibility.Visible;
                    }
                }
                return;
            }
            composerBoard.Visibility=Visibility.Collapsed;
            composerEditor.Visibility=composerSend.Visibility=mapExpanded ? Visibility.Visible : Visibility.Collapsed;
            mapWrite.IsEnabled=composerLoaded && !composerBusy;
            mapPeers.IsEnabled=anyPeer;
            mapEveryone.IsEnabled=anyDesk && composerSources.Count==0;
            if (selected!=composerSelection.Count) {
                composerSend.IsEnabled=false;
                composerBindingHint.Text="Перевірте отримувачів чернетки у чатах.";
                composerBindingHint.Visibility=Visibility.Visible;
            }
        }

        public void OpenOfficeMap() {
            if (composerExit) return;
            if (composerWindow==null) BuildComposer();
            requestedConversation=null;
            SetOfficeView(true);
            ShowComposerWindow();
        }

        void UpdateBroadcastNavigation() {
            broadcast.Template=ComposerTemplate(typeof(Button),12,false,showingMap);
            broadcast.Background=showingMap ? AeroTheme.Lagoon : AeroTheme.Pearl;
            broadcast.Foreground=showingMap ? OnAccent : SystemParameters.HighContrast ? Ink : Accent;
            broadcast.BorderThickness=new Thickness(0);
            AutomationProperties.SetItemStatus(broadcast,showingMap ? "Відкрито" : "");
        }

        void SetOfficeView(bool map) {
            if (map==showingMap) return;
            showingMap=map;
            UpdateBroadcastNavigation();
            officeMap.Visibility=map ? Visibility.Visible : Visibility.Collapsed;
            conversationSurface.Visibility=map ? Visibility.Collapsed : Visibility.Visible;
            if (composerWindow.IsVisible) Motion.Reveal(map ? (FrameworkElement)officeMap : conversationSurface);
            if (map) {
                ConversationId=draftConversation;
                mapExpanded=HasComposerDraft() || composerSelection.Count>0;
            }
            UpdateComposerControls();
        }
    }
}
