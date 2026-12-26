using System.Windows;

namespace MainApp;

public partial class MainWindow : Window
{
    private int count;

    public MainWindow() => InitializeComponent();

    private void OnClick(object sender, RoutedEventArgs e) => Counter.Text = (++count).ToString();
}
