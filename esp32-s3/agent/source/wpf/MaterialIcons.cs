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

        // Softer, rounder drawings for the conversation surfaces.
        public const string ArrowUp = "M12 19 V5.5 M5.8 11.7 L12 5.5 L18.2 11.7";
        public const string Compose = "M11 4.5 H8 Q3.5 4.5 3.5 9 V16 Q3.5 20.5 8 20.5 H15 Q19.5 20.5 19.5 16 V13 M9 15 L10 10.8 L17.2 3.6 Q18.6 2.2 20 3.6 L20.4 4 Q21.8 5.4 20.4 6.8 L13.2 14 Z";
        public const string Attach = "M8.5 13 L14.8 6.7 A2.2 2.2 0 0 1 17.9 9.8 L10.6 17.1 A4 4 0 0 1 4.9 11.4 L13 3.3 A5.7 5.7 0 0 1 21.1 11.4 L12.5 20";
        public const string File = "M8 3.5 H13.5 L19.5 9.5 V17 Q19.5 20.5 16 20.5 H8 Q4.5 20.5 4.5 17 V7 Q4.5 3.5 8 3.5 Z M13.5 4 V7 Q13.5 9.5 16 9.5 H19";
        public const string Folder = "M3 8 Q3 5 6 5 H9 Q10 5 10.8 5.8 L12.5 7.5 H18 Q21 7.5 21 10.5 V16 Q21 19.5 17.5 19.5 H6.5 Q3 19.5 3 16 Z";
        public const string FolderOpen = "M3 17.5 V8 Q3 5 6 5 H9 L11.5 7.5 H17 Q19.5 7.5 19.5 10 M3 18 L5.8 12 Q6.3 10.8 8 10.8 H21.5 L19 17.4 Q18.2 19.5 16 19.5 H5 Q3.6 19.5 3 18 Z";
        public const string Emoji = "M21 12 A9 9 0 1 1 3 12 A9 9 0 1 1 21 12 Z M7.6 13.7 C9.2 17.6 14.8 17.6 16.4 13.7 M8.4 9.1 H8.9 M15.1 9.1 H15.6";
        public const string Group = "M13.2 8 A3.2 3.2 0 1 1 6.8 8 A3.2 3.2 0 1 1 13.2 8 Z M3 19 V17.8 C3 12 17 12 17 17.8 V19 Z M16.5 5.4 C20.2 5.9 20.2 10.4 16.8 11.1 M18.5 14.2 Q21 15.5 21 18.8";
        public const string Copy = "M11.5 7.5 H17 Q20.5 7.5 20.5 11 V17.5 Q20.5 21 17 21 H11.5 Q8 21 8 17.5 V11 Q8 7.5 11.5 7.5 Z M5 16 Q3.5 15.4 3.5 13 V6.5 Q3.5 3 7 3 H13 Q15 3 16 4.5";
        public const string Reply = "M9.5 5.5 L3.5 11.5 L9.5 17.5 M4 11.5 H13.5 Q20.5 11.5 20.5 18.5 V19";
        public const string Forward = "M14.5 5.5 L20.5 11.5 L14.5 17.5 M20 11.5 H10.5 Q3.5 11.5 3.5 18.5 V19";
        public const string Office = "M6.5 4 H9.5 Q11 4 11 5.5 V8.5 Q11 10 9.5 10 H6.5 Q5 10 5 8.5 V5.5 Q5 4 6.5 4 Z M14.5 4 H17.5 Q19 4 19 5.5 V8.5 Q19 10 17.5 10 H14.5 Q13 10 13 8.5 V5.5 Q13 4 14.5 4 Z M6.5 14 H9.5 Q11 14 11 15.5 V18.5 Q11 20 9.5 20 H6.5 Q5 20 5 18.5 V15.5 Q5 14 6.5 14 Z M14.5 14 H17.5 Q19 14 19 15.5 V18.5 Q19 20 17.5 20 H14.5 Q13 20 13 18.5 V15.5 Q13 14 14.5 14 Z";
        public const string Check ="M4 12.4 L9.3 17.4 L20 6.5";
        public const string Close = "M6.3 6.3 L17.7 17.7 M17.7 6.3 L6.3 17.7";
        public const string Send = "M3.5 4 L21 11.5 Q21.8 12 21 12.5 L3.5 20 L5.8 13.2 L14.2 12 L5.8 10.8 Z";
        public const string Chat = "M10 3 C15.5 2.6 20.5 3 21.2 8.4 C22.1 14.4 19.7 17.8 16 18.3 Q13.5 18.8 10.8 18.4 Q8.7 20.4 5 21.4 Q6.1 18.9 6 17.3 C3.4 16.2 2.8 13.7 3 10.1 Q3.2 3.6 10 3 Z M7.8 8.5 H16.8 M7.8 12.7 H13.6";
        public const string Network = "M10 3.5 H14 Q15.5 3.5 15.5 5 V7 Q15.5 8.5 14 8.5 H10 Q8.5 8.5 8.5 7 V5 Q8.5 3.5 10 3.5 Z M3 16 H9 V20.5 H3 Z M15 16 H21 V20.5 H15 Z M12 8.5 V12 M6 16 V13 Q6 12 7 12 H17 Q18 12 18 13 V16";
        public const string Restart = "M3.8 4.5 V10 H9.3 M4.2 9.6 A8 8 0 1 1 4.6 16";
        public const string Refresh = "M20.2 4.5 V10 H14.7 M19.8 9.6 A8 8 0 1 0 19.4 16";
        public const string Update = "M12 3.5 V15 M7.3 10.5 L12 15.2 L16.7 10.5 M3.8 16 V18 Q3.8 20.5 6.3 20.5 H17.7 Q20.2 20.5 20.2 18 V16";
        public const string Exit = "M10.2 4 H6.7 Q3.5 4 3.5 7.2 V16.8 Q3.5 20 6.7 20 H10.2 M9 12 H21 M16.4 7.4 L21 12 L16.4 16.6";
        public const string More = "M5.3 11.5 V12.5 M12 11.5 V12.5 M18.7 11.5 V12.5";
        public const string Save = "M6 3.5 H16.5 L20.5 7.5 V18 Q20.5 20.5 18 20.5 H6 Q3.5 20.5 3.5 18 V6 Q3.5 3.5 6 3.5 Z M7.5 3.8 V8 Q7.5 9.5 9 9.5 H14.5 Q16 9.5 16 8 V3.8 M7.5 20 V15.5 Q7.5 14 9 14 H15 Q16.5 14 16.5 15.5 V20";
    }
}
