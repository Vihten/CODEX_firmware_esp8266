using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace OfficeChat {
    static class AeroTheme {
        // Light moves across these materials on a diagonal. The writing surface stays opaque.
        public static readonly Brush Glass = Finish("#F2FFFFFF","#EFF1F7FF","#ECDCECF3",SystemColors.WindowBrush);
        public static readonly Brush Pearl = Finish("#FFFCFDFF","#FFF7FAFF","#FFF5F4FA",SystemColors.WindowBrush);
        public static readonly Brush Lagoon = Finish("#4046A5","#354593","#253569",SystemColors.HighlightBrush);
        public static readonly Brush Ice = Finish("#EEF7F7FF","#EDDEEFF9","#EFEAE7FA",SystemColors.ControlBrush);
        public static readonly Brush Meadow = Finish("#E0FFDA","#B3F1DA","#B7E9F5",SystemColors.ControlBrush);
        public static readonly Brush Horizon = Art();

        static Color ColorOf(string hex) { return (Color)ColorConverter.ConvertFromString(hex); }

        static Brush Finish(string from,string mid,string to,Brush accessible) {
            if(SystemParameters.HighContrast) return accessible;
            var brush=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(1,1)};
            brush.GradientStops.Add(new GradientStop(ColorOf(from),0));
            brush.GradientStops.Add(new GradientStop(ColorOf(mid),0.58));
            brush.GradientStops.Add(new GradientStop(ColorOf(to),1));
            brush.Freeze();
            return brush;
        }

        static Brush Art() {
            if(SystemParameters.HighContrast) return SystemColors.WindowBrush;
            var image=new BitmapImage();
            using(var stream=typeof(AeroTheme).Assembly.GetManifestResourceStream("OfficeChat.NeoAero.jpg")) {
                if(stream==null) return Ice;
                image.BeginInit();
                image.CacheOption=BitmapCacheOption.OnLoad;
                image.StreamSource=stream;
                image.EndInit();
            }
            image.Freeze();
            var brush=new ImageBrush(image) {Stretch=Stretch.UniformToFill,AlignmentX=AlignmentX.Right};
            brush.Freeze();
            return brush;
        }
    }
}
