using System;
using System.Globalization;
using System.IO;
using Forms=System.Windows.Forms;

namespace OfficeChat {
    partial class ChatApp {
        // Keep native check marks and keyboard navigation in the existing tray menu.
        static void StyleAirDropMenu(Forms.ToolStripMenuItem item) {
            item.DropDown.Padding=item.Owner.Padding;
            item.DropDown.Opening+=delegate {
                var parent=item.Owner;
                item.DropDown.Renderer=parent.Renderer;
                item.DropDown.BackColor=parent.BackColor;
                item.DropDown.ForeColor=parent.ForeColor;
            };
        }

        void AirDropFlag(Forms.ToolStripMenuItem menu,string name,string label,string hint,string marker,bool defaultOn=false) {
            var item=new Forms.ToolStripMenuItem(label) {
                Name=name,ToolTipText=hint,AccessibleDescription=hint,Padding=menu.Padding
            };
            string path=Path.Combine(Root,marker);
            Action refresh=delegate {item.Checked=defaultOn!=File.Exists(path);};
            item.Click+=delegate {
                Guard(delegate {
                    if(item.Checked!=defaultOn) File.Delete(path);
                    else WriteBoardSetting(path,"1");
                });
                refresh();
            };
            menu.DropDownItems.Add(item);
            menu.DropDownOpening+=delegate {refresh();};
            refresh();
        }

        void AddAirDropSettings(Forms.ToolStripItemCollection items) {
            var menu=TrayItem("AirDropSettings","AirDrop",MaterialIcons.Attach);
            items.Add(menu);
            StyleAirDropMenu(menu);
            AirDropFlag(menu,"AirDropFast","Швидке надсилання через "+AirDropDelay+" с",
                "Після перетягування на готовий ПК файл надішлеться автоматично. Esc скасовує надсилання.","airdrop-confirm",true);
            AirDropFlag(menu,"AirDropDnd","Не приймати файли",
                "Призупинити вхідні передачі файлів. Повідомлення надходитимуть.","airdrop-dnd");
            AirDropFlag(menu,"AirDropKnownOnly","Лише довірені ПК",
                "Не довіряти новим ПК автоматично. Чинні підключення збережуться.","airdrop-known-only");

            menu.DropDownItems.Add(new Forms.ToolStripSeparator());
            var speed=new Forms.ToolStripMenuItem {Name="AirDropSpeed",Padding=menu.Padding};
            menu.DropDownItems.Add(speed);
            StyleAirDropMenu(speed);
            string path=Path.Combine(Root,"airdrop-speed.txt");
            Action refresh=delegate {
                int limit;
                if(!Int32.TryParse(ReadBoardSetting(path),NumberStyles.None,CultureInfo.InvariantCulture,out limit)) limit=0;
                limit=Math.Min(limit,1024);
                speed.Text="Швидкість надсилання · "+AirDropRate(limit);
                foreach(Forms.ToolStripMenuItem option in speed.DropDownItems) option.Checked=(int)option.Tag==limit;
            };
            foreach(int limit in new[]{0,1,5,10,25,50,100,250,500,1024}) {
                string value=limit.ToString(CultureInfo.InvariantCulture);
                var option=new Forms.ToolStripMenuItem(AirDropRate(limit)) {
                    Name="AirDropSpeed"+value,Tag=limit,Padding=menu.Padding
                };
                option.Click+=delegate {
                    Guard(delegate {WriteBoardSetting(path,value);});
                    refresh();
                };
                speed.DropDownItems.Add(option);
            }
            menu.DropDownOpening+=delegate {refresh();};
            refresh();
        }

        static string AirDropRate(int limit) {
            return limit==0 ? "Без обмежень" : limit.ToString(CultureInfo.InvariantCulture)+" МіБ/с";
        }
    }
}
