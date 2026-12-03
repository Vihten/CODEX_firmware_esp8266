using System.Collections.Generic;
using System.Windows.Media;

namespace OfficeChat {
    // Outlined glyphs on the same 24-unit grid. Each surface supplies its state color.
    static class MaterialIcons {
        static readonly Dictionary<string,Geometry> outlines = new Dictionary<string,Geometry>();

        public static Geometry Outline(string data) {
            lock (outlines) {
                Geometry geometry;
                if (!outlines.TryGetValue(data,out geometry)) {
                    geometry=Geometry.Parse(data);
                    geometry.Freeze();
                    outlines.Add(data,geometry);
                }
                return geometry;
            }
        }

        public const string Attach = "M8 13.5 L14.8 6.7 A2.1 2.1 0 0 1 17.8 9.7 L9.9 17.6 A4 4 0 0 1 4.2 11.9 L13 3.1 A5.8 5.8 0 0 1 21.2 11.3 L12.2 20.3";
        public const string File = "M6 3 H14 L19 8 V21 H6 Z M14 3 V8 H19";
        public const string Folder = "M3 6 H10 L12 8 H21 V19 H3 Z";
        public const string FolderOpen = "M3 18 V6 H9 L11 8 H19 V10 M3 18 L6 11 H22 L19 19 H3 Z";
        public const string Emoji = "M21 12 A9 9 0 1 1 3 12 A9 9 0 1 1 21 12 Z M8 14 Q12 20 16 14 M8.4 9 H9 M15 9 H15.6";
        public const string Group = "M13 8 A3 3 0 1 1 7 8 A3 3 0 1 1 13 8 Z M3 19 V17 C3 12.5 17 12.5 17 17 V19 Z M16 5 A3 3 0 0 1 16 11 M18 14 Q21 15 21 17 V19";
        public const string Copy = "M8 7 H20 V21 H8 Z M5 17 H4 V3 H16";
        public const string Check = "M4 12 L9 17 L20 6";
        public const string Close = "M6 6 L18 18 M18 6 L6 18";
        public const string Send = "M3 4 L21 12 L3 20 L5 13 L14 12 L5 11 Z";
        public const string Chat = "M4 4 H20 Q21 4 21 6 V16 Q21 18 19 18 H9 L4 22 V18 H3 V6 Q3 4 4 4 Z M7 9 H17 M7 13 H14";
        public const string Network = "M9 3 H15 V8 H9 Z M3 16 H9 V21 H3 Z M15 16 H21 V21 H15 Z M12 8 V12 M6 16 V12 H18 V16";
        public const string Restart = "M4 4 V10 H10 M4 10 A8.5 8.5 0 1 1 4 16";
        public const string Refresh = "M20 4 V10 H14 M20 10 A8.5 8.5 0 1 0 20 16";
        public const string Update = "M12 3 V15 M7 10 L12 15 L17 10 M4 16 V20 H20 V16";
        public const string Exit = "M10 4 H4 V20 H10 M9 12 H21 M16 7 L21 12 L16 17";
        public const string More = "M5 11.7 V12.3 M12 11.7 V12.3 M19 11.7 V12.3";
        public const string Save = "M4 3 H17 L21 7 V21 H3 V3 Z M7 3 V9 H16 V3 M7 21 V14 H17 V21";
    }
}
